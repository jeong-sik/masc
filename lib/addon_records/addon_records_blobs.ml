module Disk = Addon_records_disk
module Json = Addon_records_json

type t = { directory : string }
type error = [ Addon_records_errors.log_error | Addon_records_errors.io_error ]

let ( let* ) = Result.bind
let create directory = { directory }
let directory blobs = blobs.directory
let hex = function '0' .. '9' | 'a' .. 'f' -> true | _ -> false

let path blobs digest =
  if digest <> "" && String.for_all hex digest then Ok (Filename.concat blobs.directory (digest ^ ".json"))
  else Error (`Log_error (Json.repr_string digest ^ " is not a digest"))

let not_kept digest = `Log_error ("the log names " ^ digest ^ " and it is not kept")

let write_file path text =
  match Unix.openfile path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC; Unix.O_CLOEXEC ] 0o666 with
  | exception Unix.Unix_error (error, _, _) -> Error (Disk.io "open" path error)
  | descriptor ->
    let written = match
        ignore (Unix.write_substring descriptor text 0 (String.length text) : int);
        Unix.fsync descriptor
      with
      | () -> Ok ()
      | exception Unix.Unix_error (error, _, _) -> Error (Disk.io "write" path error) in
    Disk.close descriptor;
    written

let write blobs digest value =
  let* target = path blobs digest in
  if Sys.file_exists target then Ok ()
  else begin
    let* text = match Json.dumps ~sort_keys:true ~separators:Json.Spaced ~allow_nan:false value with
      | Ok text -> Ok text
      | Error problem -> Error (`Log_error ("a body that cannot be kept: " ^ Json.describe problem)) in
    let* () = Disk.make_directory blobs.directory in
    let temporary = Filename.concat blobs.directory (digest ^ ".tmp") in
    let* () = write_file temporary text in
    let* () = match Unix.rename temporary target with
      | () -> Ok ()
      | exception Unix.Unix_error (error, _, _) -> Error (Disk.io "rename" temporary error) in
    Disk.fsync_directory blobs.directory
  end

(* The file's first [limit] bytes, or all of them; a negative limit reads
   all, as Python's read(-1) does. *)
let contents ?limit digest file =
  match Unix.openfile file [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Error (not_kept digest)
  | exception Unix.Unix_error (error, _, _) -> Error (Disk.io "open" file error)
  | descriptor ->
    let read = match
        (match limit with
         | Some limit when limit >= 0 -> Disk.read_at descriptor 0 limit
         | Some _ | None -> Disk.read_from descriptor 0)
      with
      | text -> Ok text
      | exception Unix.Unix_error (error, _, _) -> Error (Disk.io "read" file error) in
    Disk.close descriptor;
    read

let read blobs digest =
  let* file = path blobs digest in
  let* text = contents digest file in
  let problem detail = Error (`Log_error (digest ^ " is not JSON: " ^ detail)) in
  if not (String.is_valid_utf_8 text) then problem "it is not UTF-8"
  else
    match Yojson.Safe.from_string text with
    | value -> Ok value
    | exception Yojson.Json_error detail -> problem detail

(* Python's head.decode("utf-8", "ignore"): bytes that do not decode are
   dropped, as a character cut at the limit is. *)
let valid_utf_8 text =
  let buffer = Buffer.create (String.length text) in
  let rec go index =
    if index < String.length text then begin
      let decoded = String.get_utf_8_uchar text index in
      let length = Uchar.utf_decode_length decoded in
      if Uchar.utf_decode_is_valid decoded then Buffer.add_string buffer (String.sub text index length);
      go (index + length)
    end in
  go 0;
  Buffer.contents buffer

let find_from text start sub =
  let size = String.length sub and limit = String.length text - String.length sub in
  let rec at index =
    if index > limit then None
    else if String.equal (String.sub text index size) sub then Some index
    else at (index + 1) in
  at start

let peek_request ?(limit = 8192) blobs digest =
  let* file = path blobs digest in
  let* head = contents ~limit digest file in
  let head = valid_utf_8 head in
  match find_from head 0 "\"request\"" with
  | None -> Ok None
  | Some start ->
    (match String.index_from_opt head start ':' with
     | None -> Ok None
     | Some colon ->
       let rest = String.sub head (colon + 1) (String.length head - colon - 1) in
       (* One JSON value from the start of [rest]; what follows is the result. *)
       (match Yojson.Safe.from_lexbuf (Yojson.Safe.init_lexer ()) ~stream:true (Lexing.from_string rest) with
        | `Assoc _ as request -> Ok (Some request)
        | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Ok None
        | exception (Yojson.Json_error _ | Yojson.End_of_input) -> Ok None))
