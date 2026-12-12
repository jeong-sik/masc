(* Ask Yojson for the spelling of each escape, including DEL and the
   short forms. An empty entry means to keep the source byte verbatim. *)
let escapes =
  Array.init 256 (fun code ->
    let quoted = Yojson.Safe.to_string (`String (String.make 1 (Char.chr code))) in
    if String.length quoted = 3 && Char.code quoted.[1] = code then ""
    else String.sub quoted 1 (String.length quoted - 2))
;;

(* A subtraction marks the high bit of bytes below the threshold.
   Borrow can also mark a later byte, but never precedes the first match.
   We consume only that first match and restart after it. Read little-endian
   so the first source byte is always the least significant byte. *)
let[@inline always] below bytes threshold =
  Int64.(logand (sub bytes threshold) (lognot bytes))

let[@inline always] matches bytes pattern =
  below (Int64.logxor bytes pattern) 0x0101010101010101L

(* Look for a control byte below 0x20, a quote, a backslash or DEL. *)
let[@inline always] first_escape bytes =
  let open Int64 in
  let mask =
    logand 0x8080808080808080L
      (logor
         (logor (below bytes 0x2020202020202020L) (matches bytes 0x2222222222222222L))
         (logor (matches bytes 0x5c5c5c5c5c5c5c5cL) (matches bytes 0x7f7f7f7f7f7f7f7fL)))
  in
  if mask = 0L then 8
  else if Sys.word_size = 64 then
    (* The eight flags fit in 57 bits after shifting. Avoid boxing an
       int64 at the call to trailing_zeros on native 64-bit runtimes. *)
    Int.trailing_zeros (to_int (shift_right_logical mask 7)) lsr 3
  else trailing_zeros mask lsr 3
;;

let rec next_escape s i =
  let len = String.length s in
  if i <= len - 8 then (
    let skip = first_escape (String.get_int64_le s i) in
    if skip = 8 then next_escape s (i + 8) else i + skip)
  else if i = len || String.length escapes.(Char.code s.[i]) > 0 then i
  else next_escape s (i + 1)
;;

let rec copy buffer s start =
  let stop = next_escape s start in
  if start < stop then Buffer.add_substring buffer s start (stop - start);
  if stop < String.length s then (
    Buffer.add_string buffer escapes.(Char.code s.[stop]);
    copy buffer s (stop + 1))
;;

(* The same escape positions determine the output size. Each escape
   replaces one input byte. The rest of the string stays verbatim. *)
let rec escaped_length s start length =
  let stop = next_escape s start in
  if stop = String.length s then length
  else
    let replacement = escapes.(Char.code s.[stop]) in
    escaped_length s (stop + 1) (length + String.length replacement - 1)
;;

let rec write emit_text buffer (json : Yojson.Safe.t) =
  match json with
  | `String s when String.length s >= 8 ->
    Buffer.add_char buffer '"';
    emit_text buffer s;
    Buffer.add_char buffer '"'
  | `Assoc fields ->
    Buffer.add_char buffer '{';
    write_fields emit_text buffer fields;
    Buffer.add_char buffer '}'
  | `List values ->
    Buffer.add_char buffer '[';
    write_items emit_text buffer values;
    Buffer.add_char buffer ']'
  | `Int x -> Yojson.Safe.write_int buffer x
  | `String _ | `Null | `Bool _ | `Intlit _ | `Float _ ->
    Yojson.Safe.write_json buffer json

and write_fields emit_text buffer = function
  | [] -> ()
  | (key, value) :: rest ->
    Yojson.Safe.write_string buffer key;
    Buffer.add_char buffer ':';
    write emit_text buffer value;
    (match rest with
     | [] -> ()
     | _ :: _ ->
       Buffer.add_char buffer ',';
       write_fields emit_text buffer rest)

and write_items emit_text buffer = function
  | [] -> ()
  | value :: rest ->
    write emit_text buffer value;
    (match rest with
     | [] -> ()
     | _ :: _ ->
       Buffer.add_char buffer ',';
       write_items emit_text buffer rest)
;;

let encode json =
  let buffer = Buffer.create 256 in
  write (fun dst s -> copy dst s 0) buffer json;
  Buffer.contents buffer
;;

(* If an installed Yojson changes which bytes need escaping, let that
   version write the entire tree. Only the low byte can give a hit at 0. *)
let supports_escapes =
  let rec check code =
    code = Array.length escapes
    || (Bool.equal (first_escape (Int64.of_int code) = 0) (escapes.(code) <> "")
        && check (code + 1))
  in
  check 0
;;

let to_string =
  if supports_escapes then encode else fun json -> Yojson.Safe.to_string json
;;

let byte_length json =
  if not supports_escapes then String.length (Yojson.Safe.to_string json)
  else (
    let framing = Buffer.create 256 in
    let omitted = ref 0 in
    let add_length length =
      if length > Sys.max_string_length - !omitted then
        failwith "Compact_json.byte_length: encoded string too long";
      omitted := !omitted + length
    in
    let count _buffer s = add_length (escaped_length s 0 (String.length s)) in
    write count framing json;
    add_length (Buffer.length framing);
    !omitted)
;;
