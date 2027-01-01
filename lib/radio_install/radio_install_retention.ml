module Cleanup = Fs_compat_internal.Owned_tree_cleanup
module Names = Set.Make (String)
module Publish = Radio_install_publish

open Result.Syntax

let ( / ) = Filename.concat
let digest name = Result.is_ok (Radio_station.Text.sha256 name)

(* A float cannot distinguish adjacent nanoseconds in a current Unix
   timestamp. Break ties by name only when both timestamp fields match. *)
external directory_mtime : string -> int64 * int = "masc_radio_directory_mtime"

let io work =
  try work () with
  | Unix.Unix_error (reason, operation, path) ->
    Error (Printf.sprintf "%s %s: %s" operation path (Unix.error_message reason))
  | Sys_error why -> Error why

(* Keep both the path mentioned in the declaration and the one reached
   through the public link. A missing leaf does not unpin its package. *)
let components path =
  let path = if Filename.is_relative path then Sys.getcwd () / path else path in
  let step parts = function
    | "" | "." -> parts
    | ".." -> List.drop 1 parts
    | part -> part :: parts in
  List.rev (List.fold_left step [] (String.split_on_char '/' path))

let spellings path =
  let named = components path and physical = components (Fs_compat.realpath_lenient path) in
  if named = physical then [named] else [named; physical]

let beneath ~directory ~target =
  let rec relative root path =
    match root, path with
    | [], _ -> Some path
    | r :: rest, p :: tail when String.equal r p -> relative rest tail
    | _ -> None in
  let paths = spellings target in
  List.concat_map (fun root -> List.filter_map (relative root) paths) (spellings directory)

let release_names ~releases ~target =
  beneath ~directory:releases ~target
  |> List.filter_map (function name :: _ when digest name -> Some name | _ -> None)

let release_name_for_path ~target ~releases = List.nth_opt (release_names ~releases ~target) 0

let existing path =
  match Unix.lstat path with
  | stat -> Some stat
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> None

let managed_directory ~owner_uid (stat : Unix.stats) =
  stat.st_kind = Unix.S_DIR && stat.st_uid = owner_uid && stat.st_perm land 0o022 = 0

let directory path : Cleanup.directory option =
  match existing path with
  | Some stat when managed_directory ~owner_uid:(Unix.geteuid ()) stat ->
    Some { path; device = stat.st_dev; inode = stat.st_ino;
           owner_uid = stat.st_uid; permissions = stat.st_perm }
  | None | Some _ -> None

type store = { root : Cleanup.directory; parent : Cleanup.directory; releases : Cleanup.directory }

(* Each store lies exactly two directories below the operator's physical
   workspace or data directory. Retain all identities until removal. *)
let store ~root ~releases =
  let open Option.Syntax in
  let* root = directory root in
  let* parent = directory (Filename.dirname releases) in
  let* releases = directory releases in
  if String.equal (Unix.realpath root.path) root.path && String.equal (Filename.dirname parent.path) root.path
  then Some { root; parent; releases }
  else None

let scan store (dir : Cleanup.directory) =
  let+ names = Fs_compat.read_owned_directory ~owner_uid:store.root.owner_uid
      ~ownership_root:store.root.path dir.path
    |> Result.map_error Fs_compat.owned_regular_file_read_error_to_string in
  let target name =
    let entry = dir.path / name in
    if (Unix.lstat entry).st_kind <> Unix.S_LNK then None
    else
      let link = Unix.readlink entry in
      Some (if Filename.is_relative link then dir.path / link else link) in
  names, List.filter_map target names

type collection = Station of string | Receiver

let protected store ~active_digest ~active_manifest ~collection =
  let* names, here = scan store store.releases in
  let* _, parent = scan store store.parent in
  let* _, extra = match collection with
    | Station _ -> Ok ([], [])
    | Receiver -> scan store store.root in
  let pin held target =
    List.fold_left (fun set name -> Names.add name set) held
      (release_names ~releases:store.releases.path ~target) in
  let targets = Option.to_list active_manifest @ here @ parent @ extra in
  Ok (names, List.fold_left pin (Names.singleton active_digest) targets)

type candidate = { name : string; folder : Cleanup.directory; modified : int64 * int }

let newest_first left right =
  let seconds, nanos = left.modified and other_seconds, other_nanos = right.modified in
  match Int64.compare other_seconds seconds with
  | 0 -> (match Int.compare other_nanos nanos with
    | 0 -> String.compare right.name left.name
    | order -> order)
  | order -> order

let candidate store name =
  if not (digest name) then None
  else
    let open Option.Syntax in
    let+ folder = directory (store.releases.path / name) in
    { name; folder; modified = directory_mtime folder.path }

(* Before a package recorded its owner, a --config-dir anywhere on the
   machine could still reference it. Never count an unowned package among
   this declaration's recent releases and never infer ownership from age. *)
let belongs collection item =
  match collection with
  | Receiver -> Ok true
  | Station declaration ->
    let name, expected = Publish.retention_record ~declaration in
    let+ actual = Publish.installed_text (item.folder.path / name) in
    actual = Some expected

let verify_removal collection item =
  match collection with
  | Receiver -> Ok ()
  | Station _ ->
    (* Only hash obsolete, unpinned candidates. A copied record cannot
       confer ownership of an old digest, even if the record is valid. *)
    let* actual = Radio_install_source.digest item.folder.path in
    let* owned = belongs collection item in
    if owned && String.equal actual item.name then Ok ()
    else Error "Package digest or declaration ownership changed"

let prune store ~keep ~active_digest ~active_manifest ~collection =
  let* names, held = protected store ~active_digest ~active_manifest ~collection in
  let eligible item =
    let+ owned = belongs collection item in
    if owned then Some item else None in
  let* owned = Masc_result_list.map eligible (List.filter_map (candidate store) names) in
  let older = List.filter_map Fun.id owned |> List.sort newest_first |> List.drop keep in
  let reclaim item =
    let* () = verify_removal collection item in
    Cleanup.remove_observed [store.root; store.parent; store.releases; item.folder] in
  let remove (removed, errors) item =
    if Names.mem item.name held then removed, errors
    else
      match reclaim item with
      | Ok Cleanup.Removed -> item.name :: removed, errors
      | Ok Cleanup.Already_absent -> removed, errors
      | Error why -> removed, ("Failed to prune " ^ item.folder.path ^ ": " ^ why) :: errors in
  let removed, errors = List.fold_left remove ([], []) older in
  Ok (List.rev removed, List.rev errors)

let cleanup_archive store ~installation ~declaration =
  let public = store.parent.path / installation in
  let previous = store.parent.path / ("." ^ installation ^ ".previous") in
  match existing public, directory previous with
  | Some link, Some archive when link.st_kind = Unix.S_LNK && link.st_uid = store.root.owner_uid
                                && link.st_nlink = 1
                                && String.equal (Unix.readlink public) (Filename.basename store.releases.path) ->
    let* active = Publish.active_manifest_path declaration in
    let* _, targets = scan store store.parent in
    let references target = beneath ~directory:archive.path ~target <> [] in
    if Option.exists references active || List.exists references targets then Ok false
    else
      let+ result = Cleanup.remove_observed [store.root; store.parent; archive] in
      (match result with Cleanup.Removed -> true | Cleanup.Already_absent -> false)
  | _ -> Ok false

let strings names = `List (List.map (fun name -> `String name) names)

let report pruned previous errors : Yojson.Safe.t =
  List.iter (fun error -> prerr_endline ("Warning: " ^ error)) errors;
  `Assoc [
    "pruned_releases", `Assoc pruned;
    "previous_archive_removed", `Bool previous;
    "errors", strings errors;
  ]

let prune_after_promotion ~workspace ~installation ~releases ~declaration ~active_digest ~data_dir ~keep_releases =
  let skip reason = report [] false ["Skipped GC: " ^ reason] in
  let layout = Publish.layout ~workspace ~installation ~declaration in
  if keep_releases < 1 then skip "keep-releases must be an integer >= 1"
  else if not (digest active_digest) then skip "invalid active package digest"
  else if Result.is_error (Radio_station.Text.slug installation)
          || not (String.equal releases layout.releases)
  then skip "unexpected radio release directory"
  else match io (fun () -> Publish.active_manifest_path declaration) with
    | Error _ -> skip ("could not parse " ^ declaration)
    | Ok active_manifest ->
      let collect (removed, errors) (root, releases, collection) =
        match io (fun () ->
          match store ~root ~releases with
          | None -> Ok ([], [])
          | Some store -> prune store ~keep:keep_releases ~active_digest ~active_manifest ~collection)
        with
        | Error why -> removed, ("Skipped GC for " ^ releases ^ ": " ^ why) :: errors
        | Ok (names, failures) ->
          let removed = if names = [] then removed else (releases, strings names) :: removed in
          removed, List.rev_append failures errors in
      let receiver root = root, root / "public-receiver" / "releases", Receiver in
      let receivers = match layout.public, data_dir with
        | None, _ -> []
        | Some _, Some root when not (String.equal workspace root) -> [receiver root; receiver workspace]
        | Some _, _ -> [receiver workspace] in
      let pruned, errors = List.fold_left collect ([], []) ((workspace, releases, Station declaration) :: receivers) in
      let previous, errors = match io (fun () ->
        match layout.public, store ~root:workspace ~releases with
        | Some _, Some store -> cleanup_archive store ~installation ~declaration
        | None, _ | _, None -> Ok false)
      with
      | Ok removed -> removed, errors
      | Error why -> false, ("Failed to remove previous archive: " ^ why) :: errors in
      report (List.rev pruned) previous (List.rev errors)
