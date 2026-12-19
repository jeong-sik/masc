type arg = Int of int32 | Float of float | String of string | Blob of string | True | False | Nil
type message = { address : string; args : arg list }

let max_args = 256
let max_bundle_elements = 128
let max_bundle_depth = 8
let bundle_tag = "#bundle\000"
let bundle_header_length = 16
let word = 4

type error =
  | Not_a_message
  | Unterminated_string
  | Not_utf8
  | Truncated_string_padding
  | Bad_type_tags
  | Too_many_args
  | Truncated_int32
  | Truncated_float32
  | Not_finite_float32
  | Truncated_blob_length
  | Bad_blob_length
  | Truncated_blob_padding
  | Unsupported_type_tag of string
  | Bundle_too_deep
  | Truncated_bundle_header
  | Truncated_element_header
  | Bad_element_length
  | Too_many_elements

let ( let* ) = Result.bind
let padded position = (position + word - 1) land lnot (word - 1)

(* _read_osc_string: the text up to the first NUL from [offset], and where
   the next item starts, after the NUL and its padding. *)
let read_string raw offset =
  match String.index_from_opt raw offset '\000' with
  | None -> Error Unterminated_string
  | Some nul ->
    let text = String.sub raw offset (nul - offset) in
    if not (String.is_valid_utf_8 text) then Error Not_utf8
    else if padded (nul + 1) > String.length raw then Error Truncated_string_padding
    else Ok (text, padded (nul + 1))

(* round(value, 6): the decimal text correctly rounded to six places, read
   back, as CPython's double_round does with dtoa. *)
let round6 value = float_of_string (Printf.sprintf "%.6f" value)

(* Characters, not bytes: len(typetags) - 1 in Python. The tags are UTF-8
   by now, so every byte that does not continue a character starts one. *)
let tag_count tags =
  String.fold_left (fun count byte -> if Char.code byte land 0xC0 = 0x80 then count else count + 1) 0 tags - 1

let read_args raw tags position =
  let length = String.length raw in
  let rec go index position args =
    if index >= String.length tags then Ok (List.rev args)
    else
      match tags.[index] with
      | 'i' ->
        if position + word > length then Error Truncated_int32
        else go (index + 1) (position + word) (Int (String.get_int32_be raw position) :: args)
      | 'f' ->
        if position + word > length then Error Truncated_float32
        else begin
          let value = Int32.float_of_bits (String.get_int32_be raw position) in
          if not (Float.is_finite value) then Error Not_finite_float32
          else go (index + 1) (position + word) (Float (round6 value) :: args)
        end
      | 's' ->
        let* text, position = read_string raw position in
        go (index + 1) position (String text :: args)
      | 'b' ->
        if position + word > length then Error Truncated_blob_length
        else begin
          let size = Int32.to_int (String.get_int32_be raw position) in
          let position = position + word in
          if size < 0 || position + size > length then Error Bad_blob_length
          else if padded (position + size) > length then Error Truncated_blob_padding
          else go (index + 1) (padded (position + size)) (Blob (String.sub raw position size) :: args)
        end
      | 'T' -> go (index + 1) position (True :: args)
      | 'F' -> go (index + 1) position (False :: args)
      | 'N' -> go (index + 1) position (Nil :: args)
      | _ ->
        let decode = String.get_utf_8_uchar tags index in
        Error (Unsupported_type_tag (String.sub tags index (Uchar.utf_decode_length decode))) in
  go 1 position []

(* decode_osc_message *)
let decode_message raw =
  if String.length raw = 0 || not (Char.equal raw.[0] '/') then Error Not_a_message
  else begin
    let* address, position = read_string raw 0 in
    if position >= String.length raw then Ok { address; args = [] }
    else begin
      let* tags, position = read_string raw position in
      if String.length tags = 0 || not (Char.equal tags.[0] ',') then Error Bad_type_tags
      else if tag_count tags > max_args then Error Too_many_args
      else
        let* args = read_args raw tags position in
        Ok { address; args }
    end
  end

(* _decode_osc_packet_inner: [remaining] counts down the elements every
   bundle of the packet may still hold. *)
let rec decode_inner raw ~depth_left ~remaining =
  if depth_left <= 0 then Error Bundle_too_deep
  else if String.starts_with ~prefix:bundle_tag raw then begin
    let length = String.length raw in
    let rec elements position remaining messages =
      if position >= length then Ok (List.concat (List.rev messages), remaining)
      else if position + word > length then Error Truncated_element_header
      else begin
        let size = Int32.to_int (String.get_int32_be raw position) in
        let position = position + word in
        if size <= 0 || size mod word <> 0 || position + size > length then Error Bad_element_length
        else if remaining - 1 < 0 then Error Too_many_elements
        else
          let* inner, remaining =
            decode_inner (String.sub raw position size) ~depth_left:(depth_left - 1) ~remaining:(remaining - 1) in
          elements (position + size) remaining (inner :: messages)
      end in
    if length < bundle_header_length then Error Truncated_bundle_header else elements bundle_header_length remaining []
  end
  else
    let* message = decode_message raw in
    Ok ([ message ], remaining)

let decode_packet raw =
  Result.map fst (decode_inner raw ~depth_left:max_bundle_depth ~remaining:max_bundle_elements)

type encode_error =
  | Address_not_slash
  | Not_a_string of string
  | Not_finite of float
  | Float32_overflow of float
  | Blob_too_long

let pad bytes = bytes ^ String.make (padded (String.length bytes) - String.length bytes) '\000'

let osc_string text =
  if String.is_valid_utf_8 text && not (String.contains text '\000') then Ok (pad (text ^ "\000"))
  else Error (Not_a_string text)

let int32_bytes value =
  let bytes = Bytes.create word in
  Bytes.set_int32_be bytes 0 value;
  Bytes.to_string bytes

let encode_arg = function
  | Int value -> Ok ("i", int32_bytes value)
  | Float value when not (Float.is_finite value) -> Error (Not_finite value)
  | Float value ->
    let bits = Int32.bits_of_float value in
    if Float.is_finite (Int32.float_of_bits bits) then Ok ("f", int32_bytes bits) else Error (Float32_overflow value)
  | String text -> Result.map (fun bytes -> ("s", bytes)) (osc_string text)
  | Blob bytes when String.length bytes > Int32.to_int Int32.max_int -> Error Blob_too_long
  | Blob bytes -> Ok ("b", int32_bytes (Int32.of_int (String.length bytes)) ^ pad bytes)
  | True -> Ok ("T", "")
  | False -> Ok ("F", "")
  | Nil -> Ok ("N", "")

let encode address args =
  if not (String.starts_with ~prefix:"/" address) then Error Address_not_slash
  else
    let* address = osc_string address in
    let rec go tags payload = function
      | [] -> Ok (List.rev tags, List.rev payload)
      | arg :: rest ->
        let* tag, bytes = encode_arg arg in
        go (tag :: tags) (bytes :: payload) rest in
    let* tags, payload = go [] [] args in
    let* tags = osc_string (String.concat "" ("," :: tags)) in
    Ok (address ^ tags ^ String.concat "" payload)

let arg_json = function
  | Int value -> `Int (Int32.to_int value)
  | Float value -> `Float value
  | String text -> `String text
  | Blob bytes -> `String (Signal_text.hex bytes)
  | True -> `Bool true
  | False -> `Bool false
  | Nil -> `Null

let message_json { address; args } = `Assoc [ ("address", `String address); ("args", `List (List.map arg_json args)) ]
