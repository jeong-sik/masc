module D = Digestif.SHA256
module Slices = Agent_core_digest_slices

type t = D.t
type ctx = D.ctx

let digest_size = D.digest_size
let slice_bytes = Slices.slice_bytes
let empty = D.empty
let init = D.init
let get = D.get

type bigstring = Digestif.bigstring

let feed_bigstring = D.feed_bigstring

let string_range ?off ?len s =
  Slices.range ~name:"Agent_core_sha256.feed_string" ~length:(String.length s) ?off ?len ()

let feed_range ctx s off len =
  Slices.feed (fun ctx ~off ~len s -> D.feed_string ctx ~off ~len s) ctx s off len

let feed_string ctx ?off ?len s =
  let off, len = string_range ?off ?len s in
  feed_range ctx s off len

let feed_bytes ctx ?off ?len b =
  let off, len =
    Slices.range ~name:"Agent_core_sha256.feed_bytes" ~length:(Bytes.length b) ?off ?len ()
  in
  Slices.feed (fun ctx ~off ~len b -> D.feed_bytes ctx ~off ~len b) ctx b off len

(* The primitive can run pending actions and allocate. It returns [None]
   when the system implementation is unavailable. *)
external system_digest : string -> int -> int -> int -> string option
  = "caml_masc_sha256_string"

let digest_with_system ?off ?len s =
  let off, len = string_range ?off ?len s in
  match system_digest s off len slice_bytes with
  | Some raw -> D.of_raw_string raw
  | None -> get (feed_range empty s off len)

(* Probe once so platforms without a system implementation keep a direct
   Digestif call. A later system failure still falls back for that range. *)
let digest_string =
  match system_digest "" 0 0 slice_bytes with
  | None -> (fun ?off ?len s -> get (feed_string empty ?off ?len s))
  | Some _ -> digest_with_system

let digesti_string iter =
  let ctx = ref empty in
  iter (fun s -> ctx := feed_string !ctx s);
  get !ctx

let equal = D.equal
let compare = D.unsafe_compare
let to_hex = D.to_hex

type hex_error =
  | Hex_length of int
  | Hex_character of { index : int; found : char }

(* Two characters write one byte. *)
let hex_length = 2 * digest_size

let hex_digit = function
  | '0' .. '9' as digit -> Some (Char.code digit - Char.code '0')
  | 'a' .. 'f' as digit -> Some (Char.code digit - Char.code 'a' + 10)
  | _ -> None

let of_hex text =
  let raw = Bytes.make digest_size '\000' in
  let rec read index =
    if index = hex_length then Ok (D.of_raw_string (Bytes.to_string raw))
    else
      match hex_digit text.[index] with
      | None -> Error (Hex_character { index; found = text.[index] })
      | Some digit ->
        (* The second character of a pair moves the first one up four bits. *)
        let byte = index / 2 in
        Bytes.set_uint8 raw byte ((16 * Bytes.get_uint8 raw byte) + digit);
        read (index + 1)
  in
  let length = String.length text in
  if length = hex_length then read 0 else Error (Hex_length length)

let hex_error_to_string = function
  | Hex_length length ->
    Printf.sprintf "expected %d lowercase hexadecimal characters, got length %d" hex_length length
  | Hex_character { index; found } ->
    Printf.sprintf "expected lowercase hexadecimal character at index %d, got %C" index found

let consistent_of_hex_opt = D.consistent_of_hex_opt
let to_raw_string = D.to_raw_string

let hex text = to_hex (digest_string text)
