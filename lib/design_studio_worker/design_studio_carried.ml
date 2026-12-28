module Loss = Design_studio_loss
module Shape = Argument_shape

open Result.Syntax

type t = { story : string list; lost : Loss.t list; files : (string * string) list }
type member = { path : string; offset : int; contents : string }

(* -- The tar: https://pubs.opengroup.org/onlinepubs/9799919799/utilities/pax.html#tag_20_94_13_06. -- *)

let media = "application/x-tar"
let block = 512

(* A field ends at its first NUL, or where it is full. *)
let field tar at length =
  let text = String.sub tar at length in
  match String.index_opt text '\000' with
  | Some stop -> String.sub text 0 stop
  | None -> text

(* Plain files and nothing else, which is what the engine writes. *)
let rec entries tar ~at found =
  if at + block > String.length tar then Error "it breaks off"
  else
    let field from length = field tar (at + from) length in
    let bytes = at + block in
    match field 0 100, field 156 1, field 257 5, int_of_string_opt ("0o" ^ field 124 12) with
    | "", _, _, _ -> Ok (List.rev found)
    | name, "0", "ustar", Some size when size <= String.length tar - bytes ->
      let folder = field 345 155 in
      let path = if String.equal folder "" then name else folder ^ "/" ^ name in
      let next = bytes + ((size + block - 1) / block * block) in
      entries tar ~at:next ((path, (bytes, String.sub tar bytes size)) :: found)
    | _, _, _, _ -> Error (Printf.sprintf "there is no file at its byte %d" at)

(* All of them stand in a folder with the name of the design. *)
let within folder (path, bytes) =
  let before = folder ^ "/" in
  let length = String.length before in
  if String.starts_with ~prefix:before path then Ok (String.sub path length (String.length path - length), bytes)
  else Error (Printf.sprintf "%s is not in %s" path before)

(* -- What it says of itself. -- *)

let list = "release.json"

let size = Shape.(closed (let+ (_ : string) = need "sha256" text and+ bytes = need "bytes" count in bytes))

let about = Shape.(closed (
    let+ (_ : string) = need "name" text and+ (_ : string) = need "version" text
    and+ story = need "story" (many any_text) and+ sizes = need "files" (by_name size)
    and+ lost = need "lost" (many Loss.shape) in
    story, sizes, lost))

(* A release stays as it is. One that lacks a file would lack it for ever. *)
let is_there files (path, size) = match List.assoc_opt path files with
  | Some bytes when String.length bytes = size -> Ok ()
  | Some _ | None -> Error (Printf.sprintf "it has no %s of %d bytes, and its %s names one" path size list)

let unpack ~design tar =
  let* files = entries tar ~at:0 [] in
  let* members = Masc_result_list.map (within design) files in
  let files = List.map (fun (path, (_, contents)) -> path, contents) members in
  let* text = Option.to_result (List.assoc_opt list files) ~none:("it has no " ^ list) in
  let* story, sizes, lost = match Yojson.Safe.from_string text with
    | json -> Shape.read about list json
    | exception Yojson.Json_error why -> Error (Printf.sprintf "%s is not JSON: %s" list why) in
  let+ () = Masc_result_list.iter (is_there files) sizes in
  { story; lost; files }, members

let read ~design tar = Result.map fst (unpack ~design tar)

let index ~design tar =
  let+ _, members = unpack ~design tar in
  List.map (fun (path, (offset, contents)) -> { path; offset; contents }) members

let is_text bytes = Option.is_none (Text_format.body_fault bytes)
