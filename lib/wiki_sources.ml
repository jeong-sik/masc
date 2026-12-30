type reference =
  | Repo of
      { repository : string
      ; commit : string
      ; path : string
      }
  | Board of Board_types.Post_id.t
  | Artifact of
      { id : string
      ; revision : int
      }
  | Url of string

type t =
  { references : reference list
  ; hearsay : int
  ; unread : string list
  }

let none = { references = []; hearsay = 0; unread = [] }
let heading = "## Sources"

let forms =
  [ "repo:<repository>@<commit>:<path>"
  ; "board:<post id>"
  ; "artifact:<id>@<revision>"
  ; "url:<http or https address>"
  ]
;;

let strip_cr line =
  let length = String.length line in
  if length > 0 && Char.equal line.[length - 1] '\r'
  then String.sub line 0 (length - 1)
  else line
;;

let is_fence line =
  let trimmed = String.trim line in
  String.starts_with ~prefix:"```" trimmed || String.starts_with ~prefix:"~~~" trimmed
;;

let is_heading line = String.starts_with ~prefix:"#" line

type state =
  | Before
  | In_section
  | After

let split_at separator text =
  String.index_opt text separator
  |> Option.map (fun at ->
    String.sub text 0 at, String.sub text (at + 1) (String.length text - at - 1))
;;

let is_digit = function
  | '0' .. '9' -> true
  | _ -> false
;;

let is_hex = function
  | '0' .. '9' | 'a' .. 'f' -> true
  | _ -> false
;;

(* A full Git object id. A short one can come to name two commits. *)
let is_commit text =
  List.mem (String.length text) [ 40; 64 ] && String.for_all is_hex text
;;

let repo target =
  let open Option.Syntax in
  let* repository, rest = split_at '@' target in
  let* commit, path = split_at ':' rest in
  if String.equal repository "" || String.equal path "" || not (is_commit commit)
  then None
  else Some (Repo { repository; commit; path })
;;

let board target =
  Board_types.Post_id.of_string target |> Result.to_option |> Option.map (fun id -> Board id)
;;

let artifact target =
  let open Option.Syntax in
  let* id, revision = split_at '@' target in
  let* revision =
    if String.for_all is_digit revision then int_of_string_opt revision else None
  in
  if Published_artifact.valid_id id && revision >= 1 then Some (Artifact { id; revision }) else None
;;

let url target =
  let uri = Uri.of_string target in
  match Option.map String.lowercase_ascii (Uri.scheme uri), Uri.host uri with
  | Some ("http" | "https"), Some host when not (String.equal host "") -> Some (Url target)
  | (Some _ | None), (Some _ | None) -> None
;;

(* What follows the first space after a reference is the writer's note. *)
let target_of text =
  let text = String.trim text in
  match split_at ' ' text with
  | Some (target, (_ : string)) -> target
  | None -> text
;;

let read_line line sources =
  match String.starts_with ~prefix:"- " line with
  | false -> sources
  | true ->
    let item = String.trim (String.sub line 2 (String.length line - 2)) in
    let refer read rest =
      match read (target_of rest) with
      | Some reference -> { sources with references = reference :: sources.references }
      | None -> { sources with unread = item :: sources.unread }
    in
    (match split_at ':' item with
     | Some ("repo", rest) -> refer repo rest
     | Some ("board", rest) -> refer board rest
     | Some ("artifact", rest) -> refer artifact rest
     | Some ("url", rest) -> refer url rest
     | Some ("said", (_ : string)) -> { sources with hearsay = sources.hearsay + 1 }
     | Some ((_ : string), (_ : string)) | None -> sources)
;;

let of_body body =
  let _, _, sources =
    List.fold_left
      (fun (state, in_fence, sources) raw_line ->
         let line = strip_cr raw_line in
         if is_fence line
         then state, not in_fence, sources
         else if in_fence
         then state, in_fence, sources
         else (
           match state with
           | Before ->
             if String.equal (String.trim line) heading
                && String.starts_with ~prefix:heading line
             then In_section, in_fence, sources
             else Before, in_fence, sources
           | In_section ->
             if is_heading line then After, in_fence, sources
             else In_section, in_fence, read_line line sources
           | After -> After, in_fence, sources))
      (Before, false, none)
      (String.split_on_char '\n' body)
  in
  { sources with references = List.rev sources.references; unread = List.rev sources.unread }
;;
