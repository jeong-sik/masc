module Address = Design_studio_address
module Disk = Addon_records.Disk
module Laws = Design_records_laws

open Result.Syntax

type t = { folder : string }
type last = { draft : int; version : Laws.version option }
type claim = Ours | Used of last

let create folder = { folder }
let path { folder } design = Filename.concat folder design
let told result = Result.map_error Addon_records.Errors.message result

let shape = Argument_shape.(closed (
    let+ draft = need "draft" count
    and+ version = may "version" (checked (fun text ->
        Option.to_result (Address.version_of_text text) ~none:"must be a version such as 1.0.0") text) in
    { draft; version }))

let to_text { draft; version } =
  let version = Option.map (fun version -> "version", `String (Address.version version)) version in
  Yojson.Safe.to_string (`Assoc (("draft", `Int draft) :: Option.to_list version))

(* The file is empty from the time that the name is taken until a number is
   given out: making it is one step, and it cannot be left half written. *)
let of_text = function
  | "" -> Ok { draft = 0; version = None }
  | text ->
    (match Yojson.Safe.from_string text with
     | value -> Argument_shape.read shape "the last number" value
     | exception Yojson.Json_error why -> Error why)

let last names design =
  let path = path names design in
  let* text = told (Disk.using path [ Unix.O_RDONLY ] 0 ~missing:(fun () -> Ok None)
                      (fun file -> Ok (Some (Disk.read_at file 0 max_int)))) in
  match text with
  | None -> Error (path ^ ", which has the last number of this design, is gone")
  | Some text -> Result.map_error (fun why -> path ^ " cannot be read: " ^ why) (of_text text)

let only_for_us = 0o600

let claim names design =
  let path = path names design and fsync = Unix.fsync in
  let* () = told (Disk.make_directory ~fsync names.folder) in
  let* () = match Unix.openfile path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL; Unix.O_CLOEXEC ] only_for_us with
    | file -> Ok (Unix.close file)
    | exception Unix.Unix_error (Unix.EEXIST, _, _) -> Ok ()
    | exception Unix.Unix_error (error, _, _) -> told (Error (Disk.io "make" path error)) in
  let* () = told (Disk.sync_entry ~fsync names.folder) in
  let* last = last names design in
  Ok (match last with
      | { draft = 0; version = None } -> Ours
      | { draft = _; version = _ } -> Used last)

let first_free names wished =
  let rec from count =
    let name = if count = 1 then wished else Printf.sprintf "%s-%d" wished count in
    let* claim = claim names name in
    match claim with
    | Ours -> Ok name
    | Used (_ : last) -> from (count + 1) in
  from 1

let give_out names design last =
  let path = path names design in
  told (Disk.replace ~fsync:Unix.fsync ~temporary:(path ^ ".new") path (to_text last))
