(* Named machine checkpoints. See machine_checkpoint.mli. *)

(* What a call asks for, whether a new save fits, which saves are the machine's
   own and what a page shows: proofs/machine_saves/MachineSavesLaws.v. *)
module Laws = Machine_saves_laws

type machine = Dos | Msx

let machine_to_string = function Dos -> "dos" | Msx -> "msx"

let machine_of_string = function
  | "dos" -> Some Dos
  | "msx" -> Some Msx
  | _ -> None
;;

type slot = string

let max_slot_length = 64

let slot_of_string s =
  let valid_char = function
    | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' -> true
    | _ -> false
  in
  if String.length s < 1 || String.length s > max_slot_length || not (String.for_all valid_char s)
  then Error "slot must be 1..64 letters, digits, underscores or hyphens"
  else Ok s
;;

let slot_to_string s = s

let same_slot one other =
  String.equal (String.lowercase_ascii one) (String.lowercase_ascii other)
;;

let callers_own ~own slot = Laws.callers_own same_slot own slot
let slot_field = "slot"
let cursor_field = "cursor"
let limit_field = "limit"

(* [restore_only]: the words that a machine takes only beside a slot. *)
let word ~restore_only name =
  if String.equal name slot_field then Laws.Slot
  else if List.exists (String.equal name) restore_only then Laws.Beside_a_slot name
  else if String.equal name cursor_field then Laws.Cursor
  else if String.equal name limit_field then Laws.Limit
  else Laws.Unknown_word name
;;

let words ~restore_only fields =
  List.map (fun (name, value) -> (word ~restore_only name, value)) fields
;;

let name_of_word = function
  | Laws.Slot -> slot_field
  | Laws.Cursor -> cursor_field
  | Laws.Limit -> limit_field
  | Laws.Beside_a_slot name | Laws.Unknown_word name -> name
;;

let refused = function
  | Laws.Pages_a_list ->
    "cursor and limit page the list a restore without a slot gives: pass slot to restore, or \
     cursor and limit alone to list"
  | Laws.Goes_with_a_slot name ->
    Printf.sprintf "%s goes with a slot; without one the call only lists" name
  | Laws.Not_of_a_restore name -> Printf.sprintf "%s is not an argument of a restore" name
  | Laws.Not_of_a_list name ->
    Printf.sprintf
      "a restore without a slot lists the slots and takes only cursor and limit, not %s" name
  | Laws.Not_of_a_delete word -> name_of_word word ^ " is not an argument of a delete"
  | Laws.Not_of_a_save _ -> "checkpoint arguments must be an object"
  | Laws.Names_nothing -> "slot must name the checkpoint to delete; a delete has no default"
  | Laws.Names_several -> "slot must be one string"
;;

let slot_of_value = function
  | `String value -> slot_of_string value
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
    Error "slot must be one string"
;;

let slot_of_arguments ~default = function
  | `Assoc fields ->
    (match Laws.save_call (words ~restore_only:[] fields) with
     | Laws.Saves_as None -> slot_of_string default
     | Laws.Saves_as (Some value) -> slot_of_value value
     | Laws.Save_refused why -> Error (refused why))
  | _ -> Error "checkpoint arguments must be an object"
;;

type header = { machine : machine; format : int; core : string }

type error =
  | No_slot of slot
  | Unreadable of string
  | Other_machine of { saved : machine; expected : machine }
  | Other_format of { saved : int; expected : int }
  | Corrupt of string

let error_to_string = function
  | No_slot slot -> Printf.sprintf "no checkpoint named %s" slot
  | Unreadable message -> message
  | Other_machine { saved; expected } ->
    Printf.sprintf "that checkpoint is a %s machine, not a %s one"
      (machine_to_string saved) (machine_to_string expected)
  | Other_format { saved; expected } ->
    Printf.sprintf
      "that checkpoint is format %d and this server reads only format %d; it cannot be restored"
      saved expected
  | Corrupt message -> "that checkpoint does not read: " ^ message
;;

let extension = ".ckpt"
let path ~dir slot = Filename.concat dir (slot ^ extension)
let magic = "MASC-MACHINE-CHECKPOINT\000"

(* ---------- encoding ---------- *)

let int64_bytes n =
  let b = Bytes.create 8 in
  Bytes.set_int64_be b 0 (Int64.of_int n);
  Bytes.to_string b
;;

let sized s = int64_bytes (String.length s) ^ s

type compression = Raw | Zstd

let compression_byte = function Raw -> '\000' | Zstd -> '\001'

let compression_of_byte = function
  | '\000' -> Some Raw
  | '\001' -> Some Zstd
  | _ -> None
;;

module Meta = struct
  (* The text in pieces. A game's history is megabytes and every call saves
     it, so the pieces are put together once, in the body they go out in. *)
  type piece =
    | Text of string
    | First of int * Buffer.t  (* that many bytes of a buffer that only grows *)

  type t = piece list

  let of_json json = [ Text (Yojson.Safe.to_string json) ]

  let obj fields =
    let field index (name, value) =
      Text (if index = 0 then "{" else ",") :: of_json (`String name) @ (Text ":" :: value)
    in
    match fields with
    | [] -> [ Text "{}" ]
    | _ :: _ -> List.concat (List.mapi field fields) @ [ Text "}" ]
  ;;

  let piece_length = function
    | Text text -> String.length text
    | First (length, _) -> length
  ;;

  let length t = List.fold_left (fun sum piece -> sum + piece_length piece) 0 t

  (* Where the text ends in [into]. *)
  let blit t ~into ~at =
    List.fold_left
      (fun at piece ->
         let length = piece_length piece in
         (match piece with
          | Text text -> Bytes.blit_string text 0 into at length
          | First (_, buffer) -> Buffer.blit buffer 0 into at length);
         at + length)
      at t
  ;;

  (* The array without its closing bracket. *)
  type items = Buffer.t

  let no_items () =
    let items = Buffer.create 4096 in
    Buffer.add_char items '[';
    items
  ;;

  let add items json =
    if Buffer.length items > 1 then Buffer.add_char items ',';
    Buffer.add_string items (Yojson.Safe.to_string json)
  ;;

  let array items = [ First (Buffer.length items, items); Text "]" ]
end

(* The meta behind its length, then the machine. *)
let body_of ~meta ~machine_bytes =
  let length = Meta.length meta in
  let body = Bytes.create (8 + length + String.length machine_bytes) in
  Bytes.set_int64_be body 0 (Int64.of_int length);
  let at = Meta.blit meta ~into:body ~at:8 in
  Bytes.blit_string machine_bytes 0 body at (String.length machine_bytes);
  (* Nothing else holds these bytes, and nothing writes them again. *)
  Bytes.unsafe_to_string body
;;

let encode (h : header) ~meta ~machine_bytes =
  let body = body_of ~meta ~machine_bytes in
  let compression, stored =
    match Compression_codec.compress body with
    | Compression_codec.Compressed payload -> (Zstd, payload)
    | Compression_codec.Unchanged _ -> (Raw, body)
  in
  String.concat ""
    [ magic
    ; sized (machine_to_string h.machine)
    ; sized h.core
    ; int64_bytes h.format
    ; int64_bytes (String.length body)
    ; Digest.string body
    ; String.make 1 (compression_byte compression)
    ; stored
    ]
;;

(* ---------- decoding ---------- *)

exception Bad of string

type cursor = { s : string; mutable at : int }

let take c n =
  if n < 0 || c.at + n > String.length c.s then raise (Bad "truncated");
  let v = String.sub c.s c.at n in
  c.at <- c.at + n;
  v
;;

let int64 c = Int64.to_int (String.get_int64_be (take c 8) 0)

let string c =
  let n = int64 c in
  if n < 0 then raise (Bad "negative length");
  take c n
;;

(* The header is the first bytes of the file, ahead of the body. [take] is how
   the bytes arrive, so a string in memory and a file read from its front
   decode through one function. [total] is how many bytes exist: a length the
   file cannot honour is a truncation, whichever way the bytes arrive. *)
let decode_header_via ~take ~total =
  if total < String.length magic || not (String.equal (take (String.length magic)) magic)
  then raise (Bad "not a machine checkpoint");
  let int64 () = Int64.to_int (String.get_int64_be (take 8) 0) in
  let string () =
    let n = int64 () in
    if n < 0 then raise (Bad "negative length");
    take n
  in
  let machine =
    match machine_of_string (string ()) with
    | Some m -> m
    | None -> raise (Bad "unknown machine")
  in
  let core = string () in
  let format = int64 () in
  { machine; format; core }
;;

let decode_header c = decode_header_via ~take:(take c) ~total:(String.length c.s)

type contents = { header : header; meta : Yojson.Safe.t; machine_bytes : string }

(* The header check, the checksum and the decompression: everything a reader
   needs regardless of whether it goes on to split the body into [meta] and
   the machine bytes, or stops at [meta] alone. *)
let decode_body ~machine ~format s =
  let c = { s; at = 0 } in
  match decode_header c with
  | exception Bad message -> Error (Corrupt message)
  | h when h.machine <> machine -> Error (Other_machine { saved = h.machine; expected = machine })
  | h when h.format <> format -> Error (Other_format { saved = h.format; expected = format })
  | h ->
    (match
       let size = int64 c in
       let sum = take c 16 in
       let compression = take c 1 in
       let stored = take c (String.length s - c.at) in
       let body =
         match compression_of_byte compression.[0] with
         | Some Raw -> stored
         | Some Zstd ->
           (match Compression_codec.decompress ~orig_size:size stored with
            | Ok body -> body
            | Error message -> raise (Bad message))
         | None -> raise (Bad "unknown compression")
       in
       if String.length body <> size || not (String.equal (Digest.string body) sum) then
         raise (Bad "checksum mismatch");
       body
     with
     | body -> Ok (h, body)
     | exception Bad message -> Error (Corrupt message))
;;

let decode ~machine ~format s =
  match decode_body ~machine ~format s with
  | Error e -> Error e
  | Ok (header, body) ->
    (match
       let b = { s = body; at = 0 } in
       let meta = Yojson.Safe.from_string (string b) in
       let machine_bytes = take b (String.length body - b.at) in
       { header; meta; machine_bytes }
     with
     | contents -> Ok contents
     | exception Bad message -> Error (Corrupt message)
     | exception Yojson.Json_error message -> Error (Corrupt message))
;;

type meta_contents = { header : header; meta : Yojson.Safe.t; modified : float }

(* Same body, but the machine bytes are never sliced out: [take] on the tail
   is a [String.sub] the size of the whole guest memory, and a caller asking
   only what a checkpoint is should not pay for a copy of it. *)
let decode_meta ~machine ~format s =
  match decode_body ~machine ~format s with
  | Error e -> Error e
  | Ok (header, body) ->
    (match Yojson.Safe.from_string (string { s = body; at = 0 }) with
     | meta -> Ok (header, meta)
     | exception Bad message -> Error (Corrupt message)
     | exception Yojson.Json_error message -> Error (Corrupt message))
;;

(* ---------- files ---------- *)

let rec mkdir_p dir =
  if not (Sys.file_exists dir) then begin
    mkdir_p (Filename.dirname dir);
    try Sys.mkdir dir 0o755 with Sys_error _ when Sys.file_exists dir -> ()
  end
;;

(* Fs_compat.save_file_atomic writes a sibling temp file, fsyncs it, renames
   it over the slot and fsyncs the directory. A bare rename could leave an
   empty or partial checkpoint after a crash, and that file is the only copy
   of a campaign after a restart.

   It is not the strict variant, on purpose. Both fsync the bytes before the
   rename, which is what keeps a partial file out of the slot. They differ in
   the fsync of the directory after it: this one ignores its error, and a file
   system's refusal to fsync (EINVAL, EOPNOTSUPP, as on some tmpfs and FUSE
   mounts). What that costs is a crash right after the rename bringing back the
   previous checkpoint, which is a valid one. The strict variant would turn
   the same file systems into a permanent write failure, with no autosave at
   all. *)
let write ~dir slot header ~meta ~machine_bytes =
  let contents = encode header ~meta ~machine_bytes in
  match mkdir_p dir with
  | exception Sys_error message -> Error message
  | () -> Fs_compat.save_file_atomic (path ~dir slot) contents
;;

let read_file file = In_channel.with_open_bin file In_channel.input_all

(* The bytes of [from] under [to_], whole and unread: a checkpoint this server
   cannot decode copies like any other. The replace is [write]'s, so [to_] is
   the old file or the complete copy, and [from] is never touched. *)
let copy ~dir ~from ~to_ =
  match read_file (path ~dir from) with
  | exception Sys_error message -> Error message
  | contents -> Fs_compat.save_file_atomic (path ~dir to_) contents
;;

let load_file ~dir slot =
  let file = path ~dir slot in
  if not (Sys.file_exists file) then Error (No_slot slot)
  else
    match read_file file with
    | exception Sys_error message -> Error (Unreadable message)
    | s -> Ok (file, s)
;;

let read ~dir slot ~machine ~format =
  match load_file ~dir slot with
  | Error e -> Error e
  | Ok (_file, s) -> decode ~machine ~format s
;;

let read_meta ~dir slot ~machine ~format =
  match load_file ~dir slot with
  | Error e -> Error e
  | Ok (file, s) ->
    (match decode_meta ~machine ~format s with
     | Error e -> Error e
     | Ok (header, meta) ->
       (match Unix.stat file with
        | st -> Ok { header; meta; modified = st.Unix.st_mtime }
        | exception Unix.Unix_error (e, _, _) -> Error (Unreadable (Unix.error_message e))))
;;

(* ---------- listing ---------- *)

type entry = { slot : slot; size : int; modified : float }

let is_regular = function
  | Unix.S_REG -> true
  | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK -> false
;;

(* One readdir and one stat a name; nothing is opened. ENOENT on the stat is
   a file removed after the readdir, which is no longer saved. Any other
   failure stops the listing instead of leaving a slot out unsaid. *)
let entries ~dir ~suffix =
  if not (Sys.file_exists dir) then Ok []
  else
    match Sys.readdir dir with
    | exception Sys_error message -> Error message
    | names ->
      let rec go acc = function
        | [] -> Ok acc
        | name :: rest ->
          if not (Filename.check_suffix name suffix) then go acc rest
          else (
            match slot_of_string (Filename.chop_suffix name suffix) with
            | Error _ -> go acc rest
            | Ok slot ->
              (match Unix.stat (Filename.concat dir name) with
               | exception Unix.Unix_error (Unix.ENOENT, _, _) -> go acc rest
               | exception Unix.Unix_error (e, _, _) ->
                 Error (Printf.sprintf "%s: %s" name (Unix.error_message e))
               | st when not (is_regular st.Unix.st_kind) -> go acc rest
               | st ->
                 go ({ slot; size = st.Unix.st_size; modified = st.Unix.st_mtime } :: acc) rest))
      in
      go [] (Array.to_list names)
;;

(* ---------- keeping ---------- *)

type slot_cap = int

let slot_cap_of_int n =
  if n < 1 then Error (Printf.sprintf "a slot cap is 1 or more, not %d" n) else Ok n
;;

type full = { kept : int; cap : slot_cap; to_free : int }

type no_room =
  | Full of full
  | Uncounted of string

let room cap ~there ~dir ~suffix ~own =
  let count () =
    match entries ~dir ~suffix with
    | Error message -> Laws.Not_counted message
    | Ok listed ->
      let slots = List.map (fun (e : entry) -> e.slot) listed in
      Laws.Counted (List.length (Laws.counting same_slot own slots))
  in
  match Laws.room_for there cap count with
  | Laws.Fits -> Ok ()
  | Laws.Is_full (kept, to_free) -> Error (Full { kept; cap; to_free })
  | Laws.Cannot_tell message -> Error (Uncounted message)
;;

type removal_error =
  | Nothing_saved of slot
  | Not_removed of string

let removal_error_to_string = function
  | Nothing_saved slot -> Printf.sprintf "nothing is saved under %s" slot
  | Not_removed message -> message
;;

let slot_to_remove_of_arguments = function
  | `Assoc fields ->
    (match Laws.delete_call (words ~restore_only:[] fields) with
     | Laws.Deletes value -> slot_of_value value
     | Laws.Delete_refused why -> Error (refused why))
  | _ -> Error "arguments must be an object"
;;

let remove ~dir ~suffix slot =
  let name = slot ^ suffix in
  match Unix.unlink (Filename.concat dir name) with
  | () -> Ok ()
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Error (Nothing_saved slot)
  | exception Unix.Unix_error (e, _, _) ->
    Error (Not_removed (Printf.sprintf "%s: %s" name (Unix.error_message e)))
;;

type limit = int

let default_limit = 50
let max_limit = 200

let limit_of_int n =
  if n < 1 || n > max_limit then Error (Printf.sprintf "limit must be 1 to %d" max_limit)
  else Ok n
;;

type position = { at_modified : float; at_slot : slot }

let machine_equal a b =
  match a, b with
  | Dos, Dos | Msx, Msx -> true
  | Dos, Msx | Msx, Dos -> false
;;

(* The cursor is base64url JSON so a caller hands it back whole instead of
   editing a part. The time travels as the float's bits: a decimal could come
   back one ulp off and land the next page on the wrong side of a row. *)
let cursor_of_position ~machine { at_modified; at_slot } =
  `Assoc
    [ ("machine", `String (machine_to_string machine))
    ; ("modified", `String (Int64.to_string (Int64.bits_of_float at_modified)))
    ; ("slot", `String at_slot)
    ]
  |> Yojson.Safe.to_string
  |> Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet
;;

let cursor_refused = "cursor is not one this listing issued; list again without cursor"

let position_of_cursor ~machine raw =
  match Base64.decode ~pad:false ~alphabet:Base64.uri_safe_alphabet raw with
  | Error (`Msg _) -> Error cursor_refused
  | Ok decoded ->
    (match Yojson.Safe.from_string decoded with
     | exception Yojson.Json_error _ -> Error cursor_refused
     | `Assoc [ ("machine", `String saved); ("modified", `String bits); ("slot", `String slot) ]
       ->
       (match machine_of_string saved, Int64.of_string_opt bits, slot_of_string slot with
        | Some saved, Some bits, Ok at_slot when machine_equal saved machine ->
          Ok { at_modified = Int64.float_of_bits bits; at_slot }
        | (Some _ | None), (Some _ | None), (Ok _ | Error _) -> Error cursor_refused)
     | `Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
       Error cursor_refused)
;;

type listing = { after : position option; limit : limit }

let listing_of_values ~machine ~cursor ~limit =
  let after =
    match cursor with
    | None -> Ok None
    | Some (`String raw) -> Result.map Option.some (position_of_cursor ~machine raw)
    | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
      Error "cursor must be one string"
  in
  let limit =
    match limit with
    | None -> Ok default_limit
    | Some (`Int n) -> limit_of_int n
    | Some (`Null | `Bool _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) ->
      Error (Printf.sprintf "limit must be an integer 1 to %d" max_limit)
  in
  match after, limit with
  | Error message, _ | _, Error message -> Error message
  | Ok after, Ok limit -> Ok { after; limit }
;;

type restore_call =
  | List_slots of listing
  | Restore of slot

let restore_call_of_arguments ~machine ~restore_only = function
  | `Assoc fields ->
    (match Laws.restore_call (words ~restore_only fields) with
     | Laws.Restores value -> Result.map (fun slot -> Restore slot) (slot_of_value value)
     | Laws.Lists (cursor, limit) ->
       Result.map (fun listing -> List_slots listing) (listing_of_values ~machine ~cursor ~limit)
     | Laws.Restore_refused why -> Error (refused why))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "arguments must be an object"
;;

type 'row page = { rows : 'row list; next : position option }

(* Newest first, then by name within one instant: a total order, so a
   position names exactly one place in it. *)
let before (one : position) (other : position) =
  match Float.compare other.at_modified one.at_modified with
  | 0 -> String.compare one.at_slot other.at_slot < 0
  | order -> order < 0
;;

let position_of (e : entry) = { at_modified = e.modified; at_slot = e.slot }

let page { after; limit } found =
  let rows, next = Laws.page position_of before after limit found in
  { rows; next }
;;

type listed = {
  slot : slot;
  size : int;
  modified : float;
  header : (header, error) result;
}

(* A listing names what each file is; the machine bytes behind the header are
   megabytes and play no part in that. Reading the front of the file keeps a
   listing of a full checkpoint directory from reading all of it. A length in
   the header that runs past the end of the file is a truncation, not a
   reason to allocate it. *)
let read_header_of_file file ~size =
  match
    In_channel.with_open_bin file (fun ic ->
      let at = ref 0 in
      let take n =
        if n < 0 || !at + n > size then raise (Bad "truncated");
        match really_input_string ic n with
        | bytes ->
          at := !at + n;
          bytes
        | exception End_of_file -> raise (Bad "truncated")
      in
      decode_header_via ~take ~total:size)
  with
  | header -> Ok header
  | exception Bad message -> Error (Corrupt message)
  | exception Sys_error message -> Error (Unreadable message)
;;

let list listing ~dir =
  match entries ~dir ~suffix:extension with
  | Error message -> Error message
  | Ok found ->
    let { rows; next } = page listing found in
    let row (e : entry) =
      { slot = e.slot
      ; size = e.size
      ; modified = e.modified
      ; header = read_header_of_file (path ~dir e.slot) ~size:e.size
      }
    in
    Ok { rows = List.map row rows; next }
;;
