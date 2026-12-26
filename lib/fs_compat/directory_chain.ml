let kept_removed : string list Atomic.t = Atomic.make []

let rec keep_removed path =
  let earlier = Atomic.get kept_removed in
  if not (List.mem path earlier || Atomic.compare_and_set kept_removed earlier (path :: earlier))
  then keep_removed path
;;

let make ~perm path =
  let require_directory p =
    match Unix.stat p with
    | { Unix.st_kind = Unix.S_DIR; _ } -> ()
    | { Unix.st_kind = Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK; _ }
    | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
      raise (Unix.Unix_error (Unix.ENOTDIR, "mkdir", p))
  in
  let rec ensure_dir (p : string) : unit =
    if String.equal p "" || String.equal p "." || String.equal p "/"
    then ()
    else (
      match Unix.stat p with
      | { Unix.st_kind = Unix.S_DIR; _ } -> ()
      | { Unix.st_kind = Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK; _ } ->
        raise (Unix.Unix_error (Unix.ENOTDIR, "mkdir", p))
      | exception Unix.Unix_error (Unix.ENOENT, _, _) when List.mem p (Atomic.get kept_removed) ->
        raise (Unix.Unix_error (Unix.ENOENT, "mkdir", p))
      | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
        let parent = Stdlib.Filename.dirname p in
        if not (String.equal parent p) then ensure_dir parent;
        (try Unix.mkdir p perm with
         | Unix.Unix_error (Unix.EEXIST, _, _) -> require_directory p)
      | exception Unix.Unix_error (Unix.ENOTDIR, _, _) ->
        raise (Unix.Unix_error (Unix.ENOTDIR, "mkdir", p)))
  in
  ensure_dir path
;;
