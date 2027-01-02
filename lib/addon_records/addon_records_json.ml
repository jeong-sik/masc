type unwritable = Not_finite of float | Not_utf8 | Repeated_key of string
type separators = Compact | Spaced

let non_finite_name x = if Float.is_nan x then "nan" else if x > 0. then "inf" else "-inf"

let describe = function
  | Not_finite x -> "Out of range float values are not JSON compliant: " ^ non_finite_name x
  | Not_utf8 -> "a string is not valid UTF-8"
  | Repeated_key key -> "an object names " ^ key ^ " twice"

let repeated names =
  let rec go = function
    | first :: (second :: _ as rest) -> if String.equal first second then Some first else go rest
    | [ _ ] | [] -> None in
  go (List.sort String.compare names)

(* The digits and exponent of "%.*e" output, "d.ddde+XX" or "de-XX", as an
   integer mantissa and the exponent of its first digit. *)
let scientific text =
  match String.split_on_char 'e' text with
  | [ mantissa; exponent ] ->
    let digits = String.concat "" (String.split_on_char '.' mantissa) in
    if digits <> "" && String.for_all (function '0' .. '9' -> true | _ -> false) digits then
      (match int_of_string_opt digits, int_of_string_opt exponent with
       | Some mantissa, Some exponent -> Some (mantissa, exponent)
       | (Some _ | None), (Some _ | None) -> None)
    else None
  | [] | [ _ ] | _ :: _ :: _ :: _ -> None

let strip_trailing_zeros digits =
  let rec last index = if index > 0 && digits.[index] = '0' then last (index - 1) else index in
  String.sub digits 0 (last (String.length digits - 1) + 1)

let rec power_of_ten n = if n <= 0 then 1 else 10 * power_of_ten (n - 1)

let reads_back x (mantissa, scale) = Float.equal (float_of_string (Printf.sprintf "%de%d" mantissa scale)) x

(* The fewest significant digits that read back as [x], with the decimal
   point's place: 1.5 is ("15", 1). At each precision the C library's
   correctly rounded "%.*e" is the closest candidate. Next to a power of
   two the float's rounding interval is narrower below than above, so the
   closest candidate can fall outside it while the next one on the other
   side of [x] is inside; that one is tried too, as Python's shortest repr
   would find it. *)
let shortest x =
  let rec at precision =
    let text = Printf.sprintf "%.*e" (precision - 1) x in
    match scientific text with
    | None -> invalid_arg ("float_repr: unexpected printf output " ^ text)
    | Some (mantissa, exponent) ->
      let scale = exponent - (precision - 1) in
      if precision >= 17 || Float.equal (float_of_string text) x then (mantissa, scale)
      else begin
        let up = (mantissa + 1, scale) in
        let down = if mantissa = power_of_ten (precision - 1) then (power_of_ten precision - 1, scale - 1)
          else (mantissa - 1, scale) in
        match List.find_opt (reads_back x) [ up; down ] with
        | Some found -> found
        | None -> at (precision + 1)
      end in
  let mantissa, scale = at 1 in
  let digits = string_of_int mantissa in
  (strip_trailing_zeros digits, String.length digits + scale)

let float_repr x =
  if not (Float.is_finite x) then invalid_arg "float_repr: not a finite float"
  else if Float.equal x 0. then (if Float.sign_bit x then "-0.0" else "0.0")
  else begin
    let digits, point = shortest (Float.abs x) in
    let sign = if x < 0. then "-" else "" in
    let count = String.length digits in
    if point <= -4 || point > 16 then begin
      let exponent = point - 1 in
      let fraction = if count > 1 then "." ^ String.sub digits 1 (count - 1) else "" in
      Printf.sprintf "%s%c%se%c%02d" sign digits.[0] fraction (if exponent < 0 then '-' else '+') (abs exponent)
    end
    else if point <= 0 then sign ^ "0." ^ String.make (-point) '0' ^ digits
    else if point >= count then sign ^ digits ^ String.make (point - count) '0' ^ ".0"
    else sign ^ String.sub digits 0 point ^ "." ^ String.sub digits point (count - point)
  end

let add_string buffer text =
  Buffer.add_char buffer '"';
  String.iter (fun c ->
    match c with
    | '"' -> Buffer.add_string buffer "\\\""
    | '\\' -> Buffer.add_string buffer "\\\\"
    | '\n' -> Buffer.add_string buffer "\\n"
    | '\r' -> Buffer.add_string buffer "\\r"
    | '\t' -> Buffer.add_string buffer "\\t"
    | '\b' -> Buffer.add_string buffer "\\b"
    | '\012' -> Buffer.add_string buffer "\\f"
    | c when Char.code c < 0x20 -> Printf.bprintf buffer "\\u%04x" (Char.code c)
    | c -> Buffer.add_char buffer c) text;
  Buffer.add_char buffer '"'

(* A string as ensure_ascii=True writes it: what is not printable ASCII
   becomes a lowercase [\uXXXX] escape, a character past U+FFFF its UTF-16
   surrogate pair. Text that is not UTF-8 is refused after writing, so what
   this writes for it does not matter. *)
let add_ascii_string buffer text =
  let escape code = Printf.bprintf buffer "\\u%04x" code in
  let rec go index =
    if index < String.length text then begin
      let decoded = String.get_utf_8_uchar text index in
      (match Uchar.to_int (Uchar.utf_decode_uchar decoded) with
       | 0x22 -> Buffer.add_string buffer "\\\""
       | 0x5c -> Buffer.add_string buffer "\\\\"
       | 0x0a -> Buffer.add_string buffer "\\n"
       | 0x0d -> Buffer.add_string buffer "\\r"
       | 0x09 -> Buffer.add_string buffer "\\t"
       | 0x08 -> Buffer.add_string buffer "\\b"
       | 0x0c -> Buffer.add_string buffer "\\f"
       | code when code >= 0x20 && code <= 0x7e -> Buffer.add_char buffer (Char.chr code)
       | code when code > 0xffff ->
         let offset = code - 0x10000 in
         escape (0xd800 lor (offset lsr 10));
         escape (0xdc00 lor (offset land 0x3ff))
       | code -> escape code);
      go (index + Uchar.utf_decode_length decoded)
    end in
  Buffer.add_char buffer '"';
  go 0;
  Buffer.add_char buffer '"'

let dumps ?(ensure_ascii = false) ~sort_keys ~separators ~allow_nan value =
  let buffer = Buffer.create 256 in
  let utf8 = ref true in
  let item, colon = match separators with Compact -> (",", ":") | Spaced -> (", ", ": ") in
  let text value =
    if not (String.is_valid_utf_8 value) then utf8 := false;
    (if ensure_ascii then add_ascii_string else add_string) buffer value in
  let rec items write = function
    | [] -> Ok ()
    | [ last ] -> write last
    | first :: rest ->
      Result.bind (write first) (fun () -> Buffer.add_string buffer item; items write rest) in
  let rec go = function
    | `Null -> Ok (Buffer.add_string buffer "null")
    | `Bool flag -> Ok (Buffer.add_string buffer (if flag then "true" else "false"))
    | `Int n -> Ok (Buffer.add_string buffer (string_of_int n))
    | `Intlit digits -> Ok (Buffer.add_string buffer digits)
    | `Float x when Float.is_finite x -> Ok (Buffer.add_string buffer (float_repr x))
    | `Float x when allow_nan ->
      Ok (Buffer.add_string buffer (if Float.is_nan x then "NaN" else if x > 0. then "Infinity" else "-Infinity"))
    | `Float x -> Error (Not_finite x)
    | `String value -> Ok (text value)
    | `List values ->
      Buffer.add_char buffer '[';
      Result.map (fun () -> Buffer.add_char buffer ']') (items go values)
    | `Assoc fields ->
      (match repeated (List.map fst fields) with
       | Some key -> Error (Repeated_key key)
       | None ->
         let fields = if sort_keys then List.stable_sort (fun (a, _) (b, _) -> String.compare a b) fields
           else fields in
         Buffer.add_char buffer '{';
         let field (key, value) = text key; Buffer.add_string buffer colon; go value in
         Result.map (fun () -> Buffer.add_char buffer '}') (items field fields)) in
  match go value with
  | Error problem -> Error problem
  | Ok () -> if !utf8 then Ok (Buffer.contents buffer) else Error Not_utf8

let writable value =
  let utf8 = ref true in
  let text value = if not (String.is_valid_utf_8 value) then utf8 := false in
  let rec all = function [] -> Ok () | value :: rest -> Result.bind (go value) (fun () -> all rest)
  and go = function
    | `Null | `Bool _ | `Int _ | `Intlit _ -> Ok ()
    | `Float x -> if Float.is_finite x then Ok () else Error (Not_finite x)
    | `String value -> Ok (text value)
    | `List values -> all values
    | `Assoc fields ->
      (match repeated (List.map fst fields) with
       | Some key -> Error (Repeated_key key)
       | None -> List.iter (fun (key, _) -> text key) fields; all (List.map snd fields)) in
  match go value with
  | Error problem -> Error problem
  | Ok () -> if !utf8 then Ok () else Error Not_utf8

let digest value =
  Result.map (fun text -> Digestif.SHA256.(digest_string text |> to_hex))
    (dumps ~sort_keys:true ~separators:Compact ~allow_nan:false value)

let digest_of_values values = Result.map_error describe (digest (`List values))

let repr_string text =
  let quote = if String.contains text '\'' && not (String.contains text '"') then '"' else '\'' in
  let buffer = Buffer.create (String.length text + 2) in
  Buffer.add_char buffer quote;
  let rec go index =
    if index < String.length text then begin
      let decoded = String.get_utf_8_uchar text index in
      let length = Uchar.utf_decode_length decoded in
      let code = Uchar.to_int (Uchar.utf_decode_uchar decoded) in
      (if not (Uchar.utf_decode_is_valid decoded) then Buffer.add_string buffer (String.sub text index length)
       else if code = Char.code quote || code = 0x5c then (Buffer.add_char buffer '\\'; Buffer.add_char buffer (Char.chr code))
       else if code = 0x09 then Buffer.add_string buffer "\\t"
       else if code = 0x0a then Buffer.add_string buffer "\\n"
       else if code = 0x0d then Buffer.add_string buffer "\\r"
       else if code < 0x20 || (code >= 0x7f && code <= 0xa0) || code = 0xad then Printf.bprintf buffer "\\x%02x" code
       else Buffer.add_string buffer (String.sub text index length));
      go (index + length)
    end in
  go 0;
  Buffer.add_char buffer quote;
  Buffer.contents buffer

let rec repr = function
  | `Null -> "None"
  | `Bool true -> "True"
  | `Bool false -> "False"
  | `Int n -> string_of_int n
  | `Intlit digits -> digits
  | `Float x when Float.is_finite x -> float_repr x
  | `Float x -> non_finite_name x
  | `String text -> repr_string text
  | `List values -> "[" ^ String.concat ", " (List.map repr values) ^ "]"
  | `Assoc fields ->
    "{" ^ String.concat ", " (List.map (fun (key, value) -> repr_string key ^ ": " ^ repr value) fields) ^ "}"

let str = function
  | `String text -> text
  | (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) as value -> repr value

(* The code points Python's str.isspace() accepts. *)
let python_space code =
  match code with
  | 0x09 | 0x0a | 0x0b | 0x0c | 0x0d | 0x1c | 0x1d | 0x1e | 0x1f | 0x20 | 0x85 | 0xa0 | 0x1680 | 0x2028
  | 0x2029 | 0x202f | 0x205f | 0x3000 -> true
  | code -> code >= 0x2000 && code <= 0x200a

(* How wide the white space at this place is, if there is any. *)
let space_at text index =
  let decoded = String.get_utf_8_uchar text index in
  if Uchar.utf_decode_is_valid decoded && python_space (Uchar.to_int (Uchar.utf_decode_uchar decoded))
  then Some (Uchar.utf_decode_length decoded) else None

let stripped text =
  let size = String.length text in
  let rec first index =
    if index >= size then size
    else match space_at text index with Some width -> first (index + width) | None -> index in
  (* [stop] is the end of the last character that is not white space. *)
  let rec last stop index =
    if index >= size then stop
    else match space_at text index with
      | Some width -> last stop (index + width)
      | None ->
        let next = index + Uchar.utf_decode_length (String.get_utf_8_uchar text index) in
        last next next in
  let start = first 0 in
  String.sub text start (last start start - start)

let is_blank text = String.equal (stripped text) ""

let words text =
  let size = String.length text in
  let rec from start index found =
    let ended () = if index > start then String.sub text start (index - start) :: found else found in
    if index >= size then List.rev (ended ())
    else match space_at text index with
      | Some width -> from (index + width) (index + width) (ended ())
      | None -> from start (index + Uchar.utf_decode_length (String.get_utf_8_uchar text index)) found in
  from 0 0 []

let contains text ~sub =
  let size = String.length sub and limit = String.length text - String.length sub in
  let rec matches index offset =
    offset >= size || (Char.equal text.[index + offset] sub.[offset] && matches index (offset + 1)) in
  let rec at index = index <= limit && (matches index 0 || at (index + 1)) in
  at 0

(* -- Reading JSON text as Python's json.loads reads it. *)

let max_depth = Addon_records_json_scan.max_depth

let parse text =
  match Yojson.Safe.from_string text with
  | value -> Ok value
  | exception Yojson.Json_error problem -> Error problem

let document ~start ~decode text =
  if not (String.is_valid_utf_8 text) then Error "it is not UTF-8"
  else
    match Addon_records_json_scan.scan text start with
    | Error problem -> Error problem
    | Ok (_, rest) when rest < String.length text -> Error (Printf.sprintf "Extra data at byte %d" rest)
    | Ok _ -> decode (if start = 0 then text else String.sub text start (String.length text - start))

let of_string text = document ~start:0 ~decode:parse text

let of_private_file_contents text =
  (* The scanner uses only its own vocabulary and absolute byte offsets.
     Yojson may quote part of the document when decoding a string. *)
  let bom = "\xEF\xBB\xBF" in
  let start = if String.starts_with ~prefix:bom text then String.length bom else 0 in
  let decode bytes = Result.map_error (fun _ -> "Invalid JSON value") (parse bytes) in
  document ~start ~decode text

let prefix_of_string text start =
  match Addon_records_json_scan.scan text start with
  | Error problem -> Error problem
  | Ok (stop, _) ->
    let prefix = String.sub text start (stop - start) in
    if String.is_valid_utf_8 prefix then parse prefix else Error "it is not UTF-8"
