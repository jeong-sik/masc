(* See .mli. *)

module Version = File_version_cache.Strict

type t = Version.version

let equal = Version.same_version

let of_stats ~now ~owner_uid kind (stats : Unix.stats) =
  if stats.Unix.st_kind = kind
     && stats.Unix.st_uid = owner_uid
     && Fs_compat.file_times_settled
          ~now
          ~mtime:stats.Unix.st_mtime
          ~ctime:stats.Unix.st_ctime
  then Some (Version.version_of_stats stats)
  else None
;;

let lstat ~now ~owner_uid kind path =
  match Unix.lstat path with
  | stats -> of_stats ~now ~owner_uid kind stats
  | exception Unix.Unix_error _ -> None
;;

type directories =
  { base : t
  ; masc : t
  ; store : t
  }

let is_cacheable_base_path base_path =
  not (Filename.is_relative base_path) && not (String.ends_with ~suffix:"/" base_path)
;;

let directories ~now ~owner_uid ~base_path dir =
  if not (is_cacheable_base_path base_path)
  then None
  else (
    let stamp = lstat ~now ~owner_uid Unix.S_DIR in
    match
      stamp base_path, stamp (Common.masc_dir_from_base_path ~base_path), stamp dir
    with
    | Some base, Some masc, Some store -> Some { base; masc; store }
    | (Some _ | None), (Some _ | None), (Some _ | None) -> None)
;;

let equal_directories a b =
  equal a.base b.base && equal a.masc b.masc && equal a.store b.store
;;
