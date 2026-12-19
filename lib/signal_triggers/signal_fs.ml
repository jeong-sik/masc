type glob = Signal_fs_glob.t
type glob_error = Signal_fs_glob.error = Empty | Holds_nul | Not_utf8 | Absolute | Parent_traversal | No_part | Names_directories

let glob = Signal_fs_glob.of_string
let separator = Signal_fs_glob.separator

type file = { size : int; modified : float }
type entry = Directory | File of file | Other

type tree = {
  lstat : string list -> entry option;
  read_dir : string list -> (string * entry) list option;
}

module Paths = Map.Make (String)

type snapshot = file Paths.t

let key path = String.concat (String.make 1 separator) path
let add path entry snapshot = match entry with File file -> Paths.add (key path) file snapshot | Directory | Other -> snapshot

(* A directory's entries whose names are UTF-8, with the names' characters. *)
let names tree path =
  match tree.read_dir path with
  | None -> []
  | Some entries -> List.filter_map (fun (name, entry) -> Option.map (fun chars -> (name, chars, entry)) (Signal_fs_glob.uchars name)) entries

(* The directory at [path] and every directory under it, depth first. *)
let directories tree path =
  let rec go found = function
    | [] -> found
    | path :: stack ->
      let below = List.filter_map (fun (name, _, entry) -> match entry with Directory -> Some (path @ [ name ]) | File _ | Other -> None) (names tree path) in
      go (path :: found) (List.rev_append below stack) in
  go [] [ path ]

let rec select tree parts path snapshot =
  match parts with
  | [] -> snapshot
  | Signal_fs_glob.Recursive :: rest -> (
    let under = directories tree path in
    match rest with
    | [] ->
      List.fold_left
        (fun snapshot directory -> List.fold_left (fun snapshot (name, _, entry) -> add (directory @ [ name ]) entry snapshot) snapshot (names tree directory))
        snapshot under
    | rest -> List.fold_left (fun snapshot directory -> select tree rest directory snapshot) snapshot under)
  | Exact name :: rest -> (
    let path = path @ [ name ] in
    match rest, tree.lstat path with
    | [], Some entry -> add path entry snapshot
    | _ :: _, Some Directory -> select tree rest path snapshot
    | [], None | _ :: _, (Some (File _ | Other) | None) -> snapshot)
  | Pattern tokens :: rest ->
    List.fold_left
      (fun snapshot (name, chars, entry) ->
        match Signal_fs_glob.matches tokens chars, rest, entry with
        | false, _, _ -> snapshot
        | true, [], entry -> add (path @ [ name ]) entry snapshot
        | true, _ :: _, Directory -> select tree rest (path @ [ name ]) snapshot
        | true, _ :: _, (File _ | Other) -> snapshot)
      snapshot (names tree path)

let scan tree glob = select tree glob [] Paths.empty
let files snapshot = List.map (fun (path, file) -> (path, file.size)) (Paths.bindings snapshot)

type change = Created of { path : string; size : int } | Modified of { path : string; size : int } | Deleted of { path : string }

let diff ~previous current =
  let present =
    Paths.fold
      (fun path file changes ->
        match Paths.find_opt path previous with
        | None -> Created { path; size = file.size } :: changes
        | Some before when before.size <> file.size || not (Float.equal before.modified file.modified) ->
          Modified { path; size = file.size } :: changes
        | Some _ -> changes)
      current [] in
  let gone = Paths.fold (fun path _ changes -> if Paths.mem path current then changes else Deleted { path } :: changes) previous [] in
  List.rev_append present (List.rev gone)

let signal ~directory change =
  let event, path, size =
    match change with
    | Created { path; size } -> ("created", path, [ ("size", `Int size) ])
    | Modified { path; size } -> ("modified", path, [ ("size", `Int size) ])
    | Deleted { path } -> ("deleted", path, []) in
  (Signal_kind.Fs_watch, [ ("directory", `String directory); ("event", `String event); ("path", `String path) ] @ size)
