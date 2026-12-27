module Disk = Addon_records.Disk

type t = { folder : string }

open Result.Syntax

let create folder = { folder }
let folder bytes = bytes.folder
let name bytes = Digestif.SHA256.(to_hex (digest_string bytes))

let letters_of_folder = 2
let beside { folder } name = Filename.concat folder (String.sub name 0 letters_of_folder)
let all found = Disk.read_at found 0 max_int
let told result = Result.map_error (fun trouble -> Addon_records.Errors.message trouble) result

let put kept bytes =
  let name = name bytes and fsync = Unix.fsync in
  let folder = beside kept name in
  let file = Filename.concat folder name in
  let written () =
    let* () = Disk.make_directory ~fsync folder in
    Disk.replace ~fsync ~temporary:(file ^ ".new") file bytes in
  let kept = Disk.using file [ Unix.O_RDONLY ] 0 ~missing:written (fun found ->
      (* It can have been renamed and not be in its folder on the disk yet. *)
      if String.equal (all found) bytes then Disk.sync_entry ~fsync folder else written ()) in
  Result.map (fun () -> name) (told kept)

let file kept wanted = Filename.concat (beside kept wanted) wanted
let has kept wanted = Sys.file_exists (file kept wanted)

let using kept wanted read =
  match told (Disk.using (file kept wanted) [ Unix.O_RDONLY ] 0
                ~missing:(fun () -> Ok None) (fun found -> Ok (Some (read found)))) with
  | Ok (Some bytes) -> Ok bytes
  | Ok None -> Error "is gone"
  | Error why ->
    prerr_endline ("Design Studio cannot read bytes: " ^ why);
    Error "cannot be read"

let get kept wanted =
  let* bytes = using kept wanted all in
  if String.equal (name bytes) wanted then Ok bytes else Error "is not what was said"

let part kept wanted ~from ~most =
  using kept wanted (fun found -> Disk.read_at found from most, (Unix.fstat found).Unix.st_size)
