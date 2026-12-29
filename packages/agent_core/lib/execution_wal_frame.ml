open Result.Syntax
module Sha256 = Agent_core_sha256

type kind =
  | Metadata
  | Batch_begin
  | Event_record
  | Batch_commit

let kind_code = function
  | Metadata -> 1
  | Batch_begin -> 2
  | Event_record -> 3
  | Batch_commit -> 4
;;

let kind_of_code = function
  | 1 -> Ok Metadata
  | 2 -> Ok Batch_begin
  | 3 -> Ok Event_record
  | 4 -> Ok Batch_commit
  | code -> Error (Printf.sprintf "unknown frame kind %d" code)
;;

let frame_magic = "MACE"
let frame_version = 1

let header_size = 48

let set_uint16_be bytes offset value =
  Bytes.set bytes offset (Char.chr ((value lsr 8) land 0xff));
  Bytes.set bytes (offset + 1) (Char.chr (value land 0xff))
;;

let get_uint16_be value offset =
  (Char.code value.[offset] lsl 8) lor Char.code value.[offset + 1]
;;

let set_int64_be bytes offset value =
  for index = 0 to 7 do
    let shift = (7 - index) * 8 in
    let byte = Int64.(to_int (logand (shift_right_logical value shift) 0xffL)) in
    Bytes.set bytes (offset + index) (Char.chr byte)
  done
;;

let get_int64_be value offset =
  let result = ref 0L in
  for index = 0 to 7 do
    result
    := Int64.logor
         (Int64.shift_left !result 8)
         (Int64.of_int (Char.code value.[offset + index]))
  done;
  !result
;;

let int64_of_length length = Int64.of_int length

let feed_string_cooperatively context value =
  let length = String.length value in
  let rec loop context offset =
    if offset = length
    then context
    else (
      let chunk_length = min Sys.io_buffer_size (length - offset) in
      let context = Sha256.feed_string context ~off:offset ~len:chunk_length value in
      let next_offset = offset + chunk_length in
      if next_offset < length then Eio.Fiber.yield ();
      loop context next_offset)
  in
  loop context 0
;;

let sha256_raw value =
  (* A single chunk has no intermediate yield. Keep the cooperative
     traversal for larger frames so a reader can still be cancelled. *)
  if String.length value <= Sys.io_buffer_size
  then Sha256.(to_raw_string (digest_string value))
  else Sha256.(to_raw_string (get (feed_string_cooperatively empty value)))
;;

let encode_header_with_digest kind ~payload_length payload_digest =
  let header = Bytes.make header_size '\000' in
  Bytes.blit_string frame_magic 0 header 0 (String.length frame_magic);
  set_uint16_be header 4 frame_version;
  Bytes.set header 6 (Char.chr (kind_code kind));
  Bytes.set header 7 '\000';
  set_int64_be header 8 (int64_of_length payload_length);
  Bytes.blit_string payload_digest 0 header 16 Sha256.digest_size;
  Bytes.unsafe_to_string header
;;

let encode_header kind payload =
  encode_header_with_digest
    kind
    ~payload_length:(String.length payload)
    (sha256_raw payload)
;;

let encode kind payload = encode_header kind payload ^ payload

let length_prefix value =
  let bytes = Bytes.make 8 '\000' in
  set_int64_be bytes 0 (int64_of_length (String.length value));
  Bytes.unsafe_to_string bytes
;;

let feed_length_prefixed feed context payload =
  let context = feed context (length_prefix payload) in
  feed context payload
;;

let feed_payload_digest = feed_length_prefixed feed_string_cooperatively
let feed_stored_payload = feed_length_prefixed (fun ctx s -> Sha256.feed_string ctx s)

type header =
  { kind : kind
  ; payload_offset : int64
  ; next_offset : int64
  ; payload_length : int
  ; payload_digest : string
  }

let decode_header ~offset ~limit bytes =
  if offset < 0L || limit < Int64.of_int header_size
     || offset > Int64.sub limit (Int64.of_int header_size)
     || String.length bytes <> header_size
  then invalid_arg "Execution_wal_frame.decode_header"
  else if not (String.equal (String.sub bytes 0 4) frame_magic)
  then Error "invalid frame magic"
  else if get_uint16_be bytes 4 <> frame_version
  then Error "unsupported frame version"
  else if Char.code bytes.[7] <> 0
  then Error "non-zero reserved frame byte"
  else (
    let* kind = kind_of_code (Char.code bytes.[6]) in
    let length = get_int64_be bytes 8 in
    let payload_offset = Int64.add offset (Int64.of_int header_size) in
    let next_offset = Int64.add payload_offset length in
    if length < 0L
    then Error "negative frame length"
    else if next_offset < payload_offset
    then Error "frame length overflow"
    else if next_offset > limit
    then Ok None
    else if length > Int64.of_int Sys.max_string_length
    then Error "frame exceeds OCaml string capacity"
    else
      Ok
        (Some
           { kind
           ; payload_offset
           ; next_offset
           ; payload_length = Int64.to_int length
           ; payload_digest = String.sub bytes 16 Sha256.digest_size
           }))
;;

type t =
  { kind : kind
  ; payload : string
  ; payload_offset : int64
  ; next_offset : int64
  ; payload_digest : string
  }

let verify_with digest (header : header) payload =
  if String.length payload = header.payload_length
     && String.equal (digest payload) header.payload_digest
  then
    Ok
      { kind = header.kind
      ; payload
      ; payload_offset = header.payload_offset
      ; next_offset = header.next_offset
      ; payload_digest = header.payload_digest
      }
  else if header.payload_length > Sys.io_buffer_size
  then Error "frame payload changed during verified read"
  else Error "frame checksum mismatch"
;;

let verify = verify_with sha256_raw

let read_stored ~offset ~limit bytes =
  if offset < 0L || limit > Int64.of_int (String.length bytes)
     || offset > limit || Int64.sub limit offset < Int64.of_int header_size
  then Error "incomplete stored frame header"
  else
    let raw = String.sub bytes (Int64.to_int offset) header_size in
    let* header = decode_header ~offset ~limit raw in
    match header with
    | None -> Error "incomplete stored frame payload"
    | Some header ->
      let payload =
        String.sub bytes (Int64.to_int header.payload_offset) header.payload_length
      in
      verify_with (fun s -> Sha256.(to_raw_string (digest_string s))) header payload
;;

let single_payload_digest payload =
  if String.length payload <= Sys.io_buffer_size
  then Sha256.digest_string (length_prefix payload ^ payload)
  else Sha256.get (feed_payload_digest Sha256.empty payload)
;;
