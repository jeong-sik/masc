let is_space_code code =
  (code >= 0x09 && code <= 0x0D)
  || (code >= 0x1C && code <= 0x20)
  || code = 0x85 || code = 0xA0 || code = 0x1680
  || (code >= 0x2000 && code <= 0x200A)
  || code = 0x2028 || code = 0x2029 || code = 0x202F || code = 0x205F || code = 0x3000

(* The character at [index]: whether it is whitespace and its length in
   bytes. An invalid byte run is one character that is not. Two calls,
   not a pair, so a scan allocates nothing per character. *)
let space_at text index =
  let decode = String.get_utf_8_uchar text index in
  Uchar.utf_decode_is_valid decode && is_space_code (Uchar.to_int (Uchar.utf_decode_uchar decode))

let size_at text index = Uchar.utf_decode_length (String.get_utf_8_uchar text index)

(* The first character at or after [index] that is whitespace when
   [space], else that is not; the length when there is none. *)
let rec find ~space text index =
  if index >= String.length text then String.length text
  else
    if Bool.equal (space_at text index) space then index else find ~space text (index + size_at text index)

let strip text =
  let length = String.length text in
  (* The first character that is not whitespace, and the end of the last. *)
  let rec go index first stop =
    if index >= length then (first, stop)
    else
      let next = index + size_at text index in
      if space_at text index then go next first stop
      else go next (match first with None -> Some index | Some _ -> first) next in
  match go 0 None 0 with None, _ -> "" | Some first, stop -> String.sub text first (stop - first)

let lstrip text =
  let first = find ~space:false text 0 in
  String.sub text first (String.length text - first)

let split text =
  let length = String.length text in
  let rec go index words =
    let start = find ~space:false text index in
    if start >= length then List.rev words
    else
      let stop = find ~space:true text start in
      go stop (String.sub text start (stop - start) :: words) in
  go 0 []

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

let decode_text_mode bytes =
  let text = decode_replace bytes in
  let buffer = Buffer.create (String.length text) in
  let length = String.length text in
  String.iteri
    (fun index byte ->
      match byte with
      | '\r' when index + 1 < length && Char.equal text.[index + 1] '\n' -> ()
      | '\r' -> Buffer.add_char buffer '\n'
      | byte -> Buffer.add_char buffer byte)
    text;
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

let is_space uchar = is_space_code (Uchar.to_int uchar)

(* The characters str.splitlines() breaks at. CR LF is one break. *)
let is_line_break = function
  | 0x0A | 0x0B | 0x0C | 0x0D | 0x1C | 0x1D | 0x1E | 0x85 | 0x2028 | 0x2029 -> true
  | _ -> false

let carriage_return = 0x0D
let line_feed = '\n'

let splitlines text =
  let length = String.length text in
  let rec go start index lines =
    if index >= length then List.rev (if index > start then String.sub text start (index - start) :: lines else lines)
    else begin
      let decode = String.get_utf_8_uchar text index in
      let size = Uchar.utf_decode_length decode in
      let code = Uchar.to_int (Uchar.utf_decode_uchar decode) in
      if Uchar.utf_decode_is_valid decode && is_line_break code then begin
        let line = String.sub text start (index - start) in
        let next =
          if code = carriage_return && index + 1 < length && Char.equal text.[index + 1] line_feed then index + 2
          else index + size in
        go next next (line :: lines)
      end
      else go start (index + size) lines
    end in
  go 0 0 []

let split_first text =
  let length = String.length text in
  let first = find ~space:false text 0 in
  let stop = find ~space:true text first in
  let next = find ~space:false text stop in
  if next >= length then None else Some (String.sub text first (stop - first), String.sub text next (length - next))

(* Each character's code point, in order, or for a byte that does not
   start a valid character, invalid_base plus the byte: four bytes an
   entry, sized by a first pass. *)
let code_size = 4
let invalid_base = 0x110000

let codes text =
  let length = String.length text in
  let rec count index n =
    if index >= length then n
    else
      let decode = String.get_utf_8_uchar text index in
      let size = Uchar.utf_decode_length decode in
      count (index + size) (n + if Uchar.utf_decode_is_valid decode then 1 else size) in
  let codes = Bytes.create (code_size * count 0 0) in
  let rec fill index n =
    if index < length then begin
      let decode = String.get_utf_8_uchar text index in
      let size = Uchar.utf_decode_length decode in
      if Uchar.utf_decode_is_valid decode then begin
        Bytes.set_int32_le codes (code_size * n) (Int32.of_int (Uchar.to_int (Uchar.utf_decode_uchar decode)));
        fill (index + size) (n + 1)
      end
      else begin
        for offset = 0 to size - 1 do
          Bytes.set_int32_le codes (code_size * (n + offset)) (Int32.of_int (invalid_base + Char.code text.[index + offset]))
        done;
        fill (index + size) (n + size)
      end
    end in
  fill 0 0;
  codes

let code_at codes index = Int32.to_int (Bytes.get_int32_le codes (code_size * index))
let code_count codes = Bytes.length codes / code_size

let capital_sigma = 0x03A3
let small_sigma = Uchar.of_int 0x03C3
let final_sigma = Uchar.of_int 0x03C2
let is_cased code = code < invalid_base && Uucp.Case.is_cased (Uchar.of_int code)
let is_case_ignorable code = code < invalid_base && Uucp.Case.is_case_ignorable (Uchar.of_int code)

(* handle_capital_sigma of CPython: a capital sigma after a cased
   character and not before one, case-ignorable characters between them
   skipped, is a final sigma. *)
let ends_word codes index =
  let length = code_count codes in
  let rec back j = if j >= 0 && is_case_ignorable (code_at codes j) then back (j - 1) else j in
  let rec ahead j = if j < length && is_case_ignorable (code_at codes j) then ahead (j + 1) else j in
  let before = back (index - 1) in
  before >= 0 && is_cased (code_at codes before)
  &&
  let after = ahead (index + 1) in
  after = length || not (is_cased (code_at codes after))

(* ASCII text lowers byte by byte: no ASCII letter has a lowercase outside
   ASCII, and there is no sigma. *)
let lower text =
  if String.for_all (fun c -> Char.code c < 0x80) text then String.lowercase_ascii text
  else begin
    let codes = codes text in
    let buffer = Buffer.create (String.length text) in
    for index = 0 to code_count codes - 1 do
      let code = code_at codes index in
      if code >= invalid_base then Buffer.add_char buffer (Char.chr (code - invalid_base))
      else if code = capital_sigma then
        Buffer.add_utf_8_uchar buffer (if ends_word codes index then final_sigma else small_sigma)
      else
        let uchar = Uchar.of_int code in
        match Uucp.Case.Map.to_lower uchar with
        | `Self -> Buffer.add_utf_8_uchar buffer uchar
        | `Uchars uchars -> List.iter (Buffer.add_utf_8_uchar buffer) uchars
    done;
    Buffer.contents buffer
  end

(* Knuth-Morris-Pratt: linear in the text whatever the needle. *)
let occurs ~sub text =
  let n = String.length sub and m = String.length text in
  if n = 0 then true
  else begin
    let fallback = Array.make n 0 in
    let k = ref 0 in
    for i = 1 to n - 1 do
      while !k > 0 && not (Char.equal sub.[i] sub.[!k]) do k := fallback.(!k - 1) done;
      if Char.equal sub.[i] sub.[!k] then incr k;
      fallback.(i) <- !k
    done;
    let rec scan i matched =
      if matched = n then true
      else if i >= m then false
      else if Char.equal text.[i] sub.[matched] then scan (i + 1) (matched + 1)
      else if matched > 0 then scan i fallback.(matched - 1)
      else scan (i + 1) 0 in
    scan 0 0
  end

let decimal uchar =
  match Uucp.Num.numeric_type uchar, Uucp.Num.numeric_value uchar with
  | `De, `Nums [ `Num value ] -> Some (Int64.to_int value)
  | (`De | `Di | `None | `Nu), (`NaN | `Nums _) -> None

let decimal_base = 10
let digit_separator = Uchar.of_char '_'
let minus = Uchar.of_char '-'
let plus = Uchar.of_char '+'

(* int(word) for a word with no whitespace in it: one sign, decimal
   digits with single underscores between them, at most
   max_integer_digits of them. The value is summed below zero, which
   reaches min_int, one further than max_int. *)
let int_of_word word =
  let length = String.length word in
  let at index =
    if index >= length then None
    else
      let decode = String.get_utf_8_uchar word index in
      if Uchar.utf_decode_is_valid decode then Some (Uchar.utf_decode_uchar decode, Uchar.utf_decode_length decode) else None in
  let digit index = Option.bind (at index) (fun (uchar, _) -> decimal uchar) in
  let sign, start =
    match if length > 0 then at 0 else None with
    | Some (uchar, size) when Uchar.equal uchar minus -> (-1, size)
    | Some (uchar, size) when Uchar.equal uchar plus -> (1, size)
    | Some _ | None -> (1, 0) in
  let rec go index digits value =
    if index = length then if digits = 0 || digits > Signal_json.max_integer_digits then None else value
    else
      match at index with
      | None -> None
      | Some (uchar, size) when Uchar.equal uchar digit_separator ->
        if digits = 0 || Option.is_none (digit (index + size)) then None else go (index + size) digits value
      | Some (uchar, size) -> (
        match decimal uchar with
        | None -> None
        | Some digit ->
          let value =
            Option.bind value (fun value ->
                if value < (min_int + digit) / decimal_base then None else Some ((value * decimal_base) - digit)) in
          go (index + size) (digits + 1) value) in
  Option.bind (go start 0 (Some 0)) (fun below ->
      if sign < 0 then Some below else if below = min_int then None else Some (-below))
