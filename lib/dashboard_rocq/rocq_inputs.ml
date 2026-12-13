module Fs = Fs_compat
module Hash = Agent_core_sha256

type failure = Unreadable | Inventory | Changed

let ( let* ) = Result.bind
let registry_path = Rocq_registry.registry_path

let read ~root ~limit path =
  match Fs.load_owned_regular_file_prefix ~ownership_root:root ~max_bytes:limit path with
  | Ok (Some r) when not r.truncated -> Ok (Some r.content)
  | Ok None -> Ok None
  | Error _ | Ok (Some _) -> Error ()
;;

let registry ~root = read ~root ~limit:65_536 (Filename.concat root registry_path)

let report ~root path = read ~root ~limit:1_048_576 path

type tree = Proofs | Extractions
type directory = { tree : tree; depth : int; relative : string }
type entry =
  | Folder of directory
  | Source of string
  | Control of string
  | Blocker of string

let roots =
  [ {tree = Proofs; depth = 0; relative = "proofs"}
  ; {tree = Extractions; depth = 0; relative = "lib"} ]
;;

let relative directory = directory.relative

let relevant tree name = match tree with
  | Proofs -> String.ends_with ~suffix:".v" name
  | Extractions ->
    String.ends_with ~suffix:"_laws.ml" name || String.ends_with ~suffix:"_laws.mli" name
;;

(* Both the receipt reader and the watcher start from fixed roots.
   Registry contents can never choose another directory to traverse. *)
let members ~root {tree; depth; relative} =
  let dir = Filename.concat root relative in
  let* names = Fs.read_owned_directory ~ownership_root:root dir
    |> Result.map_error (fun _ -> Unreadable) in
  let rec loop acc = function
    | [] -> Ok acc
    | name :: rest ->
      let file = Filename.concat relative name in
      match Unix.lstat (Filename.concat root file) with
      | exception Unix.Unix_error _ -> Error Unreadable
      | stat ->
        let include_entry item = loop ((item, stat) :: acc) rest in
        match stat.st_kind with
        | Unix.S_DIR when depth < 64 ->
          include_entry (Folder {tree; depth = depth + 1; relative = file})
        | S_REG ->
          if relevant tree name then include_entry (Source file)
          else if List.mem file Rocq_registry.control_files then include_entry (Control file)
          else loop acc rest
        | S_DIR | S_LNK | S_FIFO | S_CHR | S_BLK | S_SOCK -> include_entry (Blocker file)
  in
  loop [] names
;;

let inventory root =
  let rec visit acc = function
    | [] -> Ok (List.sort String.compare acc)
    | directory :: pending ->
      let* children = members ~root directory in
      let rec entries acc pending = function
        | [] -> visit acc pending
        | (item, _) :: rest ->
          match item with
          | Folder child -> entries acc (child :: pending) rest
          | Source file -> entries (file :: acc) pending rest
          | Control _ -> entries acc pending rest
          | Blocker _ -> Error Inventory
      in
      entries acc pending children
  in
  visit [] roots
;;

let hash bytes = Hash.to_hex (Hash.digest_string bytes)

type capture =
  { root : string
  ; observed : string list
  ; snapshots : (string * Fs.owned_regular_file_snapshot) list
  }

let capture ~root ~registry suites ~digest =
  let* observed = inventory root in
  let* files = Rocq_registry.manifest suites observed |> Result.map_error (fun () -> Inventory) in
  let manifest = Buffer.create 16384 in
  let rec collect remaining snapshots = function
    | [] -> Ok snapshots
    | name :: rest ->
      let path = Filename.concat root name in
      let limit = min remaining (4 * 1024 * 1024) in
      (match Fs.load_owned_regular_file_range ~ownership_root:root ~offset:0 ~max_bytes:limit path with
       | Error _ | Ok None -> Error Unreadable
       | Ok (Some row) ->
         if row.snapshot.file_size <> String.length row.content then Error Unreadable
         else if String.equal name registry_path && not (String.equal row.content registry)
         then Error Changed
         else (
           Printf.bprintf manifest "%s\t%s\n" name (hash row.content);
           collect (remaining - row.snapshot.file_size) ((path, row.snapshot) :: snapshots) rest))
  in
  let* snapshots = collect (32 * 1024 * 1024) [] files in
  if String.equal (hash (Buffer.contents manifest)) digest
  then Ok {root; observed; snapshots}
  else Error Changed
;;

let confirm {root; observed; snapshots} =
  let stable (path, before) =
    match Fs.load_owned_regular_file_range ~ownership_root:root ~offset:0 ~max_bytes:0 path with
    | Ok (Some after) -> Fs.equal_owned_regular_file_snapshot before after.snapshot
    | Ok None | Error _ -> false
  in
  let* after = inventory root in
  if not (List.equal String.equal observed after) then Error Inventory
  else if List.for_all stable snapshots then Ok ()
  else Error Changed
;;
