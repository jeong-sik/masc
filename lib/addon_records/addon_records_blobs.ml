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

let verify { digest; _ } value =
  match Json.digest value with
  | Ok actual when String.equal actual digest -> Ok ()
  | Ok _ -> Error (`Log_error ("the contents of " ^ digest ^ " do not match its digest"))
  | Error problem -> Error (`Log_error ("a body that cannot be kept: " ^ Json.describe problem))

let fingerprint { text; _ } = Digest.BLAKE256.string text

let decode { digest; text } =
  match Json.of_string text with
  | Ok value -> Ok value
  | Error detail -> Error (`Log_error (digest ^ " is not JSON: " ^ detail))

let read blobs digest =
  let* encoded = load blobs digest in
  decode encoded

(* A saved page has a top-level request first, then its result. Parse
   only that first member. An unrelated nested key cannot select a route,
   and an incomplete UTF-8 sequence in the result never reaches the parser. *)
let peek_request ?(limit = 8192) blobs digest =
  let* file = path blobs digest in
  let* head = contents ~limit digest file in
  let space = Addon_records_json_scan.skip_space head in
  let length = String.length head in
  let key = "\"request\"" in
  let at = space 0 in
  if at >= length || head.[at] <> '{' then Ok None
  else
    let start = space (at + 1) in
    let finish = start + String.length key in
    if finish > length || not (String.equal (String.sub head start (String.length key)) key) then Ok None
    else
      let colon = space finish in
      if colon >= length || head.[colon] <> ':' then Ok None
      else
        match Json.prefix_of_string head (colon + 1) with
          | Ok (`Assoc _ as request) -> Ok (Some request)
          | Ok (`Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) | Error _ -> Ok None
