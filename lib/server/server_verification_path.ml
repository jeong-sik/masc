type access = Metadata_only | Readable_directory | Access_denied of Unix.error
type t =
  | Absent
  | Symbolic_link of (int * int) * int * string
  | Bound of (int * int) * Unix.file_kind * int * access

let observe path =
  match Unix.lstat path with
  | status when status.Unix.st_kind = Unix.S_LNK ->
    Symbolic_link ((status.st_dev, status.st_ino), status.st_perm, Unix.readlink path)
  | status ->
    let access =
      if status.Unix.st_kind <> Unix.S_DIR then Metadata_only
      else match Unix.access path [Unix.R_OK; Unix.X_OK] with
        | () -> Readable_directory
        | exception Unix.Unix_error (error, _, _) -> Access_denied error in
    Bound ((status.st_dev, status.st_ino), status.st_kind, status.st_perm, access)
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> Absent
;;

let changed = List.exists (fun (path, before) -> observe path <> before)

let protect ~add path =
  let rec guard seen_links path =
    let parent = Filename.dirname path in
    if not (String.equal parent path) then begin
      guard seen_links parent;
      add ~guards:[path, observe path] parent
    end;
    match Unix.lstat path with
    | status when status.st_kind = Unix.S_LNK ->
      let identity = status.st_dev, status.st_ino in
      if List.mem identity seen_links then raise (Unix.Unix_error (Unix.ELOOP, "watch path", path));
      let destination = Unix.readlink path in
      let destination = if Filename.is_relative destination then Filename.concat parent destination else destination in
      guard (identity :: seen_links) destination
    | status when status.st_kind = Unix.S_DIR -> add ~guards:[] path
    | _ -> ()
    | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> ()
  in
  let path = if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path in
  guard [] path
;;
