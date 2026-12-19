let max_depth = 64
let max_integer_digits = 4300

(* _check_json_nesting_depth: brackets outside strings, counted on the text.
   A closing bracket never takes the count below zero. Quotes, backslashes
   and brackets are ASCII, and no byte of a multi-byte UTF-8 character is,
   so counting bytes gives Python's count of characters. *)
let check_depth text =
  let length = String.length text in
  let rec outside index depth =
    if index >= length then Ok ()
    else
      match text.[index] with
      | '"' -> inside (index + 1) depth
      | '[' | '{' when depth >= max_depth ->
        Error (Printf.sprintf "JSON nesting depth exceeds limit (%d)" max_depth)
      | '[' | '{' -> outside (index + 1) (depth + 1)
      | ']' | '}' -> outside (index + 1) (max 0 (depth - 1))
      | _ -> outside (index + 1) depth
  and inside index depth =
    if index >= length then Ok ()
    else
      match text.[index] with
      | '\\' -> inside (index + 2) depth
      | '"' -> outside (index + 1) depth
      | _ -> inside (index + 1) depth in
  outside 0 0

let digit_count digits =
  String.length digits - if String.length digits > 0 && digits.[0] = '-' then 1 else 0

module Keys = Map.Make (String)

(* Python's dict: a key named again keeps its first place and takes the
   later value. A map, not Hashtbl: the keys come from the network, and an
   unseeded Hashtbl turns keys made to collide into quadratic work. *)
let last_values fields =
  let last = List.fold_left (fun last (key, value) -> Keys.add key value last) Keys.empty fields in
  let rec keep kept last = function
    | [] -> List.rev kept
    | (key, _) :: rest ->
      (match Keys.find_opt key last with
       | Some value -> keep ((key, value) :: kept) (Keys.remove key last) rest
       | None -> keep kept last rest) in
  keep [] last fields

let unpaired = "a \\u escape leaves a surrogate unpaired"

(* Every value is checked, those a later key replaces too: json.loads reads
   them before the dict drops them. *)
let rec settle value =
  let ( let* ) = Result.bind in
  match value with
  | `Null | `Bool _ | `Int _ -> Ok value
  | `Float x when Float.is_finite x -> Ok value
  | `Float _ -> Error "a number is NaN, an infinity, or too large for a float"
  | `Intlit digits when digit_count digits > max_integer_digits ->
    Error (Printf.sprintf "an integer has more than %d digits" max_integer_digits)
  | `Intlit _ -> Ok value
  | `String text when String.is_valid_utf_8 text -> Ok value
  | `String _ -> Error unpaired
  | `List values ->
    let* values = settle_all values in
    Ok (`List values)
  | `Assoc fields ->
    let* () = if List.for_all (fun (key, _) -> String.is_valid_utf_8 key) fields then Ok () else Error unpaired in
    let* values = settle_all (List.map snd fields) in
    Ok (`Assoc (last_values (List.combine (List.map fst fields) values)))
and settle_all values =
  let rec go settled = function
    | [] -> Ok (List.rev settled)
    | value :: rest -> Result.bind (settle value) (fun value -> go (value :: settled) rest) in
  go [] values

let of_string text =
  Result.bind (check_depth text) (fun () -> Result.bind (Addon_records.Json.of_string text) settle)

type unwritable =
  | Not_finite of float
  | Not_utf8
  | Repeated_key of string
  | Not_an_int

(* What repr writes for a Python int: an optional minus, then 0 or digits
   that do not start with 0 (never -0), at most max_integer_digits of them,
   as str() refuses more. The reader's lexer only makes such text. *)
let python_int text =
  let length = String.length text in
  let start = if length > 0 && Char.equal text.[0] '-' then 1 else 0 in
  let is_digit = function '0' .. '9' -> true | _ -> false in
  let rec digits_from index = index >= length || (is_digit text.[index] && digits_from (index + 1)) in
  length > start && digits_from start
  && not (Char.equal text.[start] '0' && (length - start > 1 || start = 1))
  && digit_count text <= max_integer_digits

(* Addon_records writes an `Intlit's text as it is, so every one is
   checked first. *)
let rec ints_written value =
  match value with
  | `Intlit text -> python_int text
  | `Null | `Bool _ | `Int _ | `Float _ | `String _ -> true
  | `List values -> List.for_all ints_written values
  | `Assoc fields -> List.for_all (fun (_, value) -> ints_written value) fields

let to_string value =
  Result.bind (if ints_written value then Ok () else Error Not_an_int) (fun () ->
    Addon_records.Json.dumps ~ensure_ascii:true ~sort_keys:false ~separators:Addon_records.Json.Compact
      ~allow_nan:false value
    |> Result.map_error (function
      | Addon_records.Json.Not_finite x -> Not_finite x
      | Addon_records.Json.Not_utf8 -> Not_utf8
      | Addon_records.Json.Repeated_key key -> Repeated_key key))
