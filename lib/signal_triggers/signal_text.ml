let is_space code =
  (code >= 0x09 && code <= 0x0D)
  || (code >= 0x1C && code <= 0x20)
  || code = 0x85 || code = 0xA0 || code = 0x1680
  || (code >= 0x2000 && code <= 0x200A)
  || code = 0x2028 || code = 0x2029 || code = 0x202F || code = 0x205F || code = 0x3000

(* Each character as (start, length, is whitespace), in order. An invalid
   byte run is one entry that is not whitespace. *)
let characters text =
  let length = String.length text in
  let rec go index acc =
    if index >= length then List.rev acc
    else begin
      let decode = String.get_utf_8_uchar text index in
      let size = Uchar.utf_decode_length decode in
      let space = Uchar.utf_decode_is_valid decode && is_space (Uchar.to_int (Uchar.utf_decode_uchar decode)) in
      go (index + size) ((index, size, space) :: acc)
    end in
  go 0 []

let strip text =
  let kept = List.filter (fun (_, _, space) -> not space) (characters text) in
  match kept with
  | [] -> ""
  | (first, _, _) :: _ ->
    let last, size, _ = List.nth kept (List.length kept - 1) in
    String.sub text first (last + size - first)

let split text =
  let flush start stop words = if stop > start then String.sub text start (stop - start) :: words else words in
  let rec go start words = function
    | [] -> List.rev (flush start (String.length text) words)
    | (index, size, true) :: rest -> go (index + size) (flush start index words) rest
    | (_, _, false) :: rest -> go start words rest in
  go 0 [] (characters text)

let decode_replace bytes =
  let buffer = Buffer.create (String.length bytes) in
  let length = String.length bytes in
  let rec go index =
    if index < length then begin
      let decode = String.get_utf_8_uchar bytes index in
      Buffer.add_utf_8_uchar buffer (Uchar.utf_decode_uchar decode);
      go (index + Uchar.utf_decode_length decode)
    end in
  go 0;
  Buffer.contents buffer

let of_latin1 bytes =
  let buffer = Buffer.create (String.length bytes) in
  String.iter (fun byte -> Buffer.add_utf_8_uchar buffer (Uchar.of_char byte)) bytes;
  Buffer.contents buffer

let hex bytes =
  let buffer = Buffer.create (2 * String.length bytes) in
  String.iter (fun byte -> Printf.bprintf buffer "%02x" (Char.code byte)) bytes;
  Buffer.contents buffer

let saturated = 1_000_000_000

let ascii_number text =
  let is_digit = function '0' .. '9' -> true | _ -> false in
  if String.length text = 0 || not (String.for_all is_digit text) then `Not_digits
  else if String.length text > Signal_json.max_integer_digits then `Too_long
  else
    `Number
      (String.fold_left
         (fun value digit -> min saturated ((value * 10) + Char.code digit - Char.code '0'))
         0 text)
