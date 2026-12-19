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

type 'error failure = { path : string; error : 'error }

module Paths = Map.Make (String)

type snapshot = file Paths.t

(* A directory, by its path, and how many parts of the glob are still to
   apply there. The parts left are always the glob's last ones, so their
   count names them. *)
module Visits = Set.Make (struct
  type t = string * int

  let compare (path, left) (other_path, other_left) =
    match String.compare path other_path with 0 -> Int.compare left other_left | order -> order
end)

type progress = { found : snapshot; visited : Visits.t }

let watched = ""
let below path name = if String.equal path watched then name else path ^ String.make 1 Signal_fs_glob.separator ^ name

let found path entry progress =
  match entry with File file -> { progress with found = Paths.add path file progress.found } | Directory | Other -> progress

let rec fold_result f state = function
  | [] -> Ok state
  | item :: items -> Result.bind (f state item) (fun state -> fold_result f state items)

let ( let* ) = Result.bind

let scan tree root (glob : glob) =
  let failed path error = Error { path; error } in
  (* An open directory's names that are UTF-8, with their characters:
     read once however many parts use them in one visit. *)
  let listing handle path =
    lazy
      (match tree.read_dir handle with
       | Error error -> failed path error
       | Ok entries ->
         Ok (List.filter_map (fun (name, entry) -> Option.map (fun chars -> (name, chars, entry)) (Signal_fs_glob.uchars name)) entries)) in
  (* No pair reaches [enter] twice: [descend] passes over a visited one,
     and the parts after a [**] are entered only from that [**]'s own
     visit. *)
  let rec enter handle path names parts progress =
    apply handle path names parts { progress with visited = Visits.add (path, List.length parts) progress.visited }
  and descend handle path name parts progress =
    let path = below path name in
    if Visits.mem (path, List.length parts) progress.visited then Ok progress
    else
      match tree.with_child handle name (fun child -> enter child path (listing child path) parts progress) with
      | Ok (Some result) -> result
      | Ok None -> Ok progress
      | Error error -> failed path error
  and apply handle path names parts progress =
    match parts with
    | [] -> Ok progress
    | Signal_fs_glob.Recursive :: rest ->
      let* entries = Lazy.force names in
      let* progress =
        match rest with
        | [] -> Ok (List.fold_left (fun progress (name, _, entry) -> found (below path name) entry progress) progress entries)
        | _ :: _ -> enter handle path names rest progress in
      fold_result
        (fun progress (name, _, entry) ->
          match entry with Directory -> descend handle path name parts progress | File _ | Other -> Ok progress)
        progress entries
    | Exact name :: rest -> (
      match tree.entry handle name with
      | Error error -> failed (below path name) error
      | Ok entry -> (
        match rest, entry with
        | [], Some entry -> Ok (found (below path name) entry progress)
        | _ :: _, Some Directory -> descend handle path name rest progress
        | [], None | _ :: _, (Some (File _ | Other) | None) -> Ok progress))
    | Pattern tokens :: rest ->
      let* entries = Lazy.force names in
      fold_result
        (fun progress (name, chars, entry) ->
          if not (Signal_fs_glob.matches tokens chars) then Ok progress
          else
            match rest, entry with
            | [], entry -> Ok (found (below path name) entry progress)
            | _ :: _, Directory -> descend handle path name rest progress
            | _ :: _, (File _ | Other) -> Ok progress)
        progress entries in
  let* progress =
    enter root watched (listing root watched) (glob :> Signal_fs_glob.part list) { found = Paths.empty; visited = Visits.empty } in
  Ok progress.found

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
