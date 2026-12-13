module Fs = Fs_compat
module Hash = Agent_core_sha256

type failure = Unreadable | Inventory | Changed

let ( let* ) = Result.bind
let registry_path = "proofs/suites.tsv"

let read ~root ~limit path =
  match Fs.load_owned_regular_file_prefix ~ownership_root:root ~max_bytes:limit path with
  | Ok (Some r) when not r.truncated -> Ok (Some r.content)
  | Ok None -> Ok None
  | Error _ | Ok (Some _) -> Error ()
;;

let registry ~root = read ~root ~limit:65_536 (Filename.concat root registry_path)

let report ~root path =
  let parent =
    if String.starts_with ~prefix:(Filename.concat root "") path then root
    else Filename.dirname path
  in
  read ~root:parent ~limit:1_048_576 path
;;

let relevant proofs name =
  if proofs then String.ends_with ~suffix:".v" name
  else
    (* Mirror the verifier's *_laws.ml* glob and final extension check. *)
    (String.ends_with ~suffix:".ml" name || String.ends_with ~suffix:".mli" name)
    && String_util.contains_substring name "_laws.ml"
;;

(* Walk these two trees only. Do not follow symlinks or use registry
   values to choose additional scan roots. *)
let inventory root =
  let rec visit proofs depth relative found =
    if depth > 64 then Error Inventory
    else
      let dir = Filename.concat root relative in
      let* names = Fs.read_owned_directory ~ownership_root:root dir
        |> Result.map_error (fun _ -> Unreadable) in
      let rec entries acc = function
        | [] -> Ok acc
        | name :: rest ->
          let file = Filename.concat relative name in
          let* acc =
            match Unix.lstat (Filename.concat root file) with
            | exception Unix.Unix_error _ -> Error Unreadable
            | { st_kind = Unix.S_DIR; _ } ->
              if relevant proofs name then Error Inventory
              else visit proofs (depth + 1) file acc
            | { st_kind = S_REG; _ } -> Ok (if relevant proofs name then file :: acc else acc)
            | { st_kind = S_LNK | S_FIFO | S_CHR | S_BLK | S_SOCK; _ } ->
              if relevant proofs name then Error Inventory else Ok acc
          in
          entries acc rest
      in
      entries found names
  in
  let* proofs = visit true 0 "proofs" [] in
  let* names = visit false 0 "lib" proofs in
  Ok (List.sort String.compare names)
;;

let hash bytes = Hash.to_hex (Hash.digest_string bytes)

let verify ~root ~registry suites ~digest =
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
  let stable (path, before) =
    match Fs.load_owned_regular_file_range ~ownership_root:root ~offset:0 ~max_bytes:0 path with
    | Ok (Some after) -> Fs.equal_owned_regular_file_snapshot before after.snapshot
    | Ok None | Error _ -> false
  in
  if not (String.equal (hash (Buffer.contents manifest)) digest) then Error Changed
  else
    let* after = inventory root in
    if List.equal String.equal observed after && List.for_all stable snapshots then Ok ()
    else Error Changed
;;
