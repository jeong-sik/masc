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

let write_file ~fsync path text =
  Disk.using path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC ] 0o600
    ~missing:(fun () -> Error (Disk.io "open" path Unix.ENOENT))
    (fun descriptor -> Disk.write_all descriptor text; Ok (fsync descriptor))

(* The file's first [limit] bytes, or all of them; a negative limit reads
   all, as Python's read(-1) does. *)
let with_contents ?limit file ~missing use =
  Disk.using file [ Unix.O_RDONLY ] 0 ~missing (fun descriptor ->
    (* A retained body is installed by rename. Read the opened file's
       extent once, including for an unlimited read. *)
    let length = match limit with Some n when n >= 0 -> n | Some _ | None -> max_int in
    use (Disk.read_at descriptor 0 length))

let contents ?limit digest file =
  with_contents ?limit file ~missing:(fun () -> Error (not_kept digest)) Result.ok

let encode value =
  match Json.dumps ~sort_keys:true ~separators:Json.Spaced ~allow_nan:false value with
  | Ok text -> Ok text
  | Error problem -> Error (`Log_error ("a body that cannot be kept: " ^ Json.describe problem))

let same_body text previous =
  String.equal text previous ||
  match Json.of_string previous with
  | Error _ -> false
  | Ok body -> (match encode body with Ok other -> String.equal text other | Error _ -> false)

let write ?writes blobs digest value =
  let* target = path blobs digest in
  let* text = encode value in
  let create () =
    let temporary = Filename.concat blobs.directory (digest ^ ".tmp") in
    Addon_records_writes.perform writes (fun ~fsync ->
      let* () = Disk.make_directory ~fsync blobs.directory in
      let* () = write_file ~fsync temporary text in
      let* () = match Unix.rename temporary target with
        | () -> Ok ()
        | exception Unix.Unix_error (error, _, _) -> Error (Disk.io "rename" temporary error) in
      Disk.sync_entry ~fsync blobs.directory) in
  with_contents target ~missing:create (fun previous ->
    if not (same_body text previous) then
      Error (`Log_error ("a different body is already kept under " ^ digest))
    else
      (* Rename follows file sync. A visible entry can still be waiting
         for directory sync after an earlier failed write. *)
      Addon_records_writes.perform writes (fun ~fsync -> Disk.sync_entry ~fsync blobs.directory))

type encoded = { digest : string; text : string }

let load blobs digest =
  let* file = path blobs digest in
  let* text = contents digest file in
  Ok { digest; text }

let fingerprint { text; _ } = Digestif.SHA256.(digest_string text |> to_raw_string)

let decode { digest; text } =
  match Json.of_string text with
  | Ok value -> Ok value
  | Error detail -> Error (`Log_error (digest ^ " is not JSON: " ^ detail))

let read blobs digest =
  let* encoded = load blobs digest in
  decode encoded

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
       (* One JSON value after the colon; what follows is the result. *)
       (match Json.prefix_of_string head (colon + 1) with
        | Ok (`Assoc _ as request) -> Ok (Some request)
        | Ok (`Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) | Error _ -> Ok None))
