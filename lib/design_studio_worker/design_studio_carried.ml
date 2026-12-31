module Loss = Design_studio_loss
module Shape = Argument_shape

open Result.Syntax

type file = { path : string; offset : int; contents : string }
type t = { story : string list; lost : Loss.t list; begins : Yojson.Safe.t option; files : file list }

(* -- The tar: https://pubs.opengroup.org/onlinepubs/9799919799/utilities/pax.html#tag_20_94_13_06. -- *)

let media = "application/x-tar"
let block = 512

(* A field ends at its first NUL, or where it is full. *)
let field tar at length =
  let text = String.sub tar at length in
  match String.index_opt text '\000' with
  | Some stop -> String.sub text 0 stop
  | None -> text

let has_magic tar ~at = String.equal (field tar (at + 257) 5) "ustar"
let is_one start = String.length start >= block && has_magic start ~at:0

(* Plain files and nothing else, which is what the engine writes. *)
let rec entries tar ~at found =
  if at + block > String.length tar then Error "it breaks off"
  else
    let field from length = field tar (at + from) length in
    let bytes = at + block in
    match field 0 100, field 156 1, has_magic tar ~at, int_of_string_opt ("0o" ^ field 124 12) with
    | "", _, _, _ -> Ok (List.rev found)
    | name, "0", true, Some size when size <= String.length tar - bytes ->
      let folder = field 345 155 in
      let path = if String.equal folder "" then name else folder ^ "/" ^ name in
      let next = bytes + ((size + block - 1) / block * block) in
      entries tar ~at:next ({ path; offset = bytes; contents = String.sub tar bytes size } :: found)
    | _, _, _, _ -> Error (Printf.sprintf "there is no file at its byte %d" at)

(* All of them stand in a folder with the name of the design. *)
let within folder ({ path; _ } as file) =
  let before = folder ^ "/" in
  let length = String.length before in
  if String.starts_with ~prefix:before path then
    Ok { file with path = String.sub path length (String.length path - length) }
  else Error (Printf.sprintf "%s is not in %s" path before)

let contents files path =
  Option.map (fun { contents; _ } -> contents) (List.find_opt (fun file -> String.equal file.path path) files)

(* -- What it says of itself. -- *)

let list = "release.json"

let size = Shape.(closed (let+ (_ : string) = need "sha256" text and+ bytes = need "bytes" count in bytes))

let about = Shape.(closed (
    let+ (_ : string) = need "name" text and+ (_ : string option) = may "version" text
    and+ story = need "story" (many any_text) and+ sizes = need "files" (by_name size)
    and+ lost = need "lost" (many Loss.shape) and+ begins = may "begin" anything in
    story, sizes, lost, begins))

(* A release stays as it is. One that lacks a file would lack it for ever. *)
let is_there files (path, size) = match contents files path with
  | Some bytes when String.length bytes = size -> Ok ()
  | Some _ | None -> Error (Printf.sprintf "it has no %s of %d bytes, and its %s names one" path size list)

let read ~design tar =
  let* files = entries tar ~at:0 [] in
  let* files = Masc_result_list.map (within design) files in
  let* text = Option.to_result (contents files list) ~none:("it has no " ^ list) in
  let* story, sizes, lost, begins = match Yojson.Safe.from_string text with
    | json -> Shape.read about list json
    | exception Yojson.Json_error why -> Error (Printf.sprintf "%s is not JSON: %s" list why) in
  let+ () = Masc_result_list.iter (is_there files) sizes in
  { story; lost; begins; files }

let is_text bytes = Option.is_none (Text_format.body_fault bytes)
