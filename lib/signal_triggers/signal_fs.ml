type glob = Signal_fs_glob.t
type glob_error = Signal_fs_glob.error =
  | Empty
  | Holds_nul
  | Not_utf8
  | Absolute
  | Parent_traversal
  | No_part
  | Names_directories
  | Name_too_long

let glob = Signal_fs_glob.of_string

type file = { size : int; modified : float }
type entry = Directory | File of file | Other

type ('directory, 'error) tree = {
  entry : 'directory -> string -> (entry option, 'error) result;
  read_dir : 'directory -> ((string * entry) list, 'error) result;
  with_child : 'a. 'directory -> string -> ('directory -> 'a) -> ('a option, 'error) result;
}

type step = Listing | Lookup
type 'error failure = { path : string; step : step; error : 'error }

module Paths = Map.Make (String)

type snapshot = file Paths.t
type 'error scan = { found : snapshot; unread : 'error failure list }

let empty = Paths.empty

(* A directory, by its path, and how many parts of the glob are still to
   apply there. The parts left are always the glob's last ones, so their
   count names them. *)
module Visits = Set.Make (struct
  type t = string * int

  let compare (path, left) (other_path, other_left) =
    match String.compare path other_path with 0 -> Int.compare left other_left | order -> order
end)

type 'error progress = { files : snapshot; visited : Visits.t; failures : 'error failure Paths.t }

let watched = ""
let separator = String.make 1 Signal_fs_glob.separator
let below path name = if String.equal path watched then name else path ^ separator ^ name

let found path entry progress =
  match entry with File file -> { progress with files = Paths.add path file progress.files } | Directory | Other -> progress

(* One failure a path. Two routes to one place can fail at different
   steps: a failed listing learned that a directory is there, which a
   failed lookup never did, so the listing's failure stands. *)
let failing path step error progress =
  match Paths.find_opt path progress.failures, step with
  | Some { step = Listing; _ }, (Listing | Lookup) | Some { step = Lookup; _ }, Lookup -> progress
  | (Some { step = Lookup; _ } | None), Listing | None, Lookup ->
    { progress with failures = Paths.add path { path; step; error } progress.failures }

let scan tree root (glob : glob) =
  (* An open directory's names that are UTF-8, with their characters:
     read once however many parts use them in one visit. *)
  let listing handle =
    lazy
      (Result.map
         (List.filter_map (fun (name, entry) -> Option.map (fun chars -> (name, chars, entry)) (Signal_fs_glob.uchars name)))
         (tree.read_dir handle)) in
  (* No pair reaches [enter] twice: [descend] passes over a visited one,
     and the parts after a [**] are entered only from that [**]'s own
     visit. *)
  let rec enter handle path names parts progress =
    apply handle path names parts { progress with visited = Visits.add (path, List.length parts) progress.visited }
  and descend handle path name parts progress =
    let path = below path name in
    if Visits.mem (path, List.length parts) progress.visited then progress
    else
      match tree.with_child handle name (fun child -> enter child path (listing child) parts progress) with
      | Ok (Some progress) -> progress
      | Ok None -> progress
      | Error error -> failing path Listing error progress
  and apply handle path names parts progress =
    match parts with
    | [] -> progress
    | Signal_fs_glob.Recursive :: rest -> (
      match Lazy.force names with
      | Error error -> failing path Listing error progress
      | Ok entries ->
        let progress =
          match rest with
          | [] -> List.fold_left (fun progress (name, _, entry) -> found (below path name) entry progress) progress entries
          | _ :: _ -> enter handle path names rest progress in
        List.fold_left
          (fun progress (name, _, entry) ->
            match entry with Directory -> descend handle path name parts progress | File _ | Other -> progress)
          progress entries)
    | Exact name :: rest -> (
      match tree.entry handle name with
      | Error error -> failing (below path name) Lookup error progress
      | Ok entry -> (
        match rest, entry with
        | [], Some entry -> found (below path name) entry progress
        | _ :: _, Some Directory -> descend handle path name rest progress
        | [], None | _ :: _, (Some (File _ | Other) | None) -> progress))
    | Pattern tokens :: rest -> (
      match Lazy.force names with
      | Error error -> failing path Listing error progress
      | Ok entries ->
        List.fold_left
          (fun progress (name, chars, entry) ->
            if not (Signal_fs_glob.matches tokens chars) then progress
            else
              match rest, entry with
              | [], entry -> found (below path name) entry progress
              | _ :: _, Directory -> descend handle path name rest progress
              | _ :: _, (File _ | Other) -> progress)
          progress entries) in
  let progress =
    enter root watched (listing root) (glob :> Signal_fs_glob.part list)
      { files = Paths.empty; visited = Visits.empty; failures = Paths.empty } in
  match Paths.find_opt watched progress.failures with
  | Some failure -> Error failure
  | None -> Ok { found = progress.files; unread = List.map snd (Paths.bindings progress.failures) }

type change = Created of { path : string; size : int } | Modified of { path : string; size : int } | Deleted of { path : string }

(* The files found, and each previous file the scan could not read: under
   a directory it could not list, and at or under a name it could not
   look up, whose kind it never learned. A directory it could not list
   is a directory now, so a file once at its path is gone. *)
let kept ~previous scan =
  let keep kept (path, file) = if Paths.mem path kept then kept else Paths.add path file kept in
  List.fold_left
    (fun kept { path; step; _ } ->
      let kept =
        match step, Paths.find_opt path previous with
        | Lookup, Some file -> keep kept (path, file)
        | Lookup, None | Listing, (Some _ | None) -> kept in
      let inside = path ^ separator in
      Seq.fold_left keep kept (Seq.take_while (fun (key, _) -> String.starts_with ~prefix:inside key) (Paths.to_seq_from inside previous)))
    scan.found scan.unread

let changes ~previous current =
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

let diff ~previous scan =
  let current = kept ~previous scan in
  (current, changes ~previous current)

let signal ~directory change =
  let event, path, size =
    match change with
    | Created { path; size } -> ("created", path, [ ("size", `Int size) ])
    | Modified { path; size } -> ("modified", path, [ ("size", `Int size) ])
    | Deleted { path } -> ("deleted", path, []) in
  (Signal_kind.Fs_watch, [ ("directory", `String directory); ("event", `String event); ("path", `String path) ] @ size)
