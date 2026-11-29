(* Every number has one form, so structural equality is value equality:
   - [Int] is an integer that fits an OCaml int.
   - [Big] is any other integer, as a sign and decimal digits with no
     leading zero.
   - [Fraction] is a finite binary64 with a fractional part. Every binary64
     of magnitude 2^52 or more is an integer, so a [Fraction] is always
     smaller than 2^52 in magnitude and truncates to an exact [int]. *)
type number =
  | Int of int
  | Big of { negative : bool; digits : string }
  | Fraction of float

type t =
  | Null
  | Bool of bool
  | Number of number
  | String of string
  | Array of t list
  | Object of (string * t) list

type parse_error =
  | Not_utf_8 of { offset : int }
  | Unescaped_control of { offset : int }
  | Comment of { offset : int }
  | Syntax of string
  | Non_finite_number of { pointer : string }
  | Duplicate_member of { pointer : string; name : string }

let parse_error_to_string = function
  | Not_utf_8 { offset } -> Printf.sprintf "byte %d: JSON text is UTF-8 (RFC 8259 section 8.1)" offset
  | Unescaped_control { offset } ->
    Printf.sprintf "byte %d: a string escapes every character below U+0020 (RFC 8259 section 7)" offset
  | Comment { offset } -> Printf.sprintf "byte %d: JSON has no comments" offset
  | Syntax message -> message
  | Non_finite_number { pointer } ->
    Printf.sprintf "%S: NaN, Infinity and fraction or exponent literals beyond binary64 are refused"
      pointer
  | Duplicate_member { pointer; name } ->
    Printf.sprintf "%S: member %S appears more than once" pointer name

let pointer_append pointer token =
  let escaped =
    String.concat "~1"
      (List.map (fun part -> String.concat "~0" (String.split_on_char '~' part))
         (String.split_on_char '/' token))
  in
  pointer ^ "/" ^ escaped

(* [text] is an optional '-' and decimal digits with no leading zero, as a
   JSON integer literal and "%.0f" both write it. *)
let of_integer_text text =
  match int_of_string_opt text with
  | Some i -> Int i
  | None ->
    let negative = String.length text > 0 && text.[0] = '-' in
    let digits = if negative then String.sub text 1 (String.length text - 1) else text in
    Big { negative; digits }

let int_range = 4611686018427387904. (* 2^62: [Float.to_int] is exact below it *)

let of_float f =
  if Float.is_integer f then
    if Float.abs f < int_range then Int (Float.to_int f)
    else of_integer_text (Printf.sprintf "%.0f" f)
  else Fraction f

let map_result f items =
  let rec go acc = function
    | [] -> Ok (List.rev acc)
    | item :: rest ->
      (match f item with
       | Ok value -> go (value :: acc) rest
       | Error _ as error -> error)
  in
  go [] items

let first_repeat members =
  let seen = Hashtbl.create (List.length members) in
  List.find_map (fun (name, _) ->
    if Hashtbl.mem seen name then Some name
    else begin
      Hashtbl.replace seen name ();
      None
    end)
    members

let rec of_yojson_at pointer (json : Yojson.Safe.t) =
  match json with
  | `Null -> Ok Null
  | `Bool b -> Ok (Bool b)
  | `Int i -> Ok (Number (Int i))
  | `Intlit text -> Ok (Number (of_integer_text text))
  | `Float f ->
    if Float.is_finite f then Ok (Number (of_float f)) else Error (Non_finite_number { pointer })
  | `String s -> Ok (String s)
  | `List items ->
    items
    |> List.mapi (fun index item -> (index, item))
    |> map_result (fun (index, item) ->
      of_yojson_at (pointer_append pointer (string_of_int index)) item)
    |> Result.map (fun values -> Array values)
  | `Assoc members ->
    (match first_repeat members with
     | Some name -> Error (Duplicate_member { pointer; name })
     | None ->
       members
       |> map_result (fun (name, value) ->
         of_yojson_at (pointer_append pointer name) value
         |> Result.map (fun value -> (name, value)))
       |> Result.map (fun members -> Object members))

let first_invalid_utf_8 text =
  let rec go i =
    if i >= String.length text then None
    else
      let decoded = String.get_utf_8_uchar text i in
      if Uchar.utf_decode_is_valid decoded then go (i + Uchar.utf_decode_length decoded)
      else Some (Not_utf_8 { offset = i })
  in
  go 0

(* Yojson reads raw control characters in strings, and comments; neither is
   JSON. Outside a string, '/' can only begin a comment. *)
let first_lenient_byte text =
  let n = String.length text in
  let rec outside i =
    if i >= n then None
    else
      match text.[i] with
      | '"' -> inside (i + 1)
      | '/' -> Some (Comment { offset = i })
      | _ -> outside (i + 1)
  and inside i =
    if i >= n then None
    else
      match text.[i] with
      | '"' -> outside (i + 1)
      | '\\' -> inside (i + 2)
      | c when Char.code c < 0x20 -> Some (Unescaped_control { offset = i })
      | _ -> inside (i + 1)
  in
  outside 0

let parse text =
  match first_invalid_utf_8 text with
  | Some error -> Error error
  | None ->
    (match first_lenient_byte text with
     | Some error -> Error error
     | None ->
       (match Yojson.Safe.from_string text with
        | json -> of_yojson_at "" json
        | exception Yojson.Json_error message -> Error (Syntax message)))

let is_integer = function Int _ | Big _ -> true | Fraction _ -> false
let to_int = function Int i -> Some i | Big _ | Fraction _ -> None

let number_to_string = function
  | Int i -> string_of_int i
  | Big { negative; digits } -> (if negative then "-" else "") ^ digits
  | Fraction f -> Printf.sprintf "%.17g" f

let compare_magnitude a b =
  match Int.compare (String.length a) (String.length b) with
  | 0 -> String.compare a b
  | by_length -> by_length

(* [f] is a [Fraction], so it is never equal to [i]: on equal integer parts
   the fractional part decides. *)
let compare_fraction_int f i =
  let whole = Float.trunc f in
  match Int.compare (Float.to_int whole) i with
  | 0 -> Float.compare f whole
  | by_whole -> by_whole

(* A [Big] lies outside the int range and a [Fraction] inside it, so a
   [Big] against either of the others is decided by its sign. *)
let compare_number a b =
  match a, b with
  | Int x, Int y -> Int.compare x y
  | Fraction x, Fraction y -> Float.compare x y
  | Fraction f, Int i -> compare_fraction_int f i
  | Int i, Fraction f -> - compare_fraction_int f i
  | Big x, Big y ->
    (match x.negative, y.negative with
     | false, true -> 1
     | true, false -> -1
     | false, false -> compare_magnitude x.digits y.digits
     | true, true -> compare_magnitude y.digits x.digits)
  | Big { negative; _ }, (Int _ | Fraction _) -> if negative then -1 else 1
  | (Int _ | Fraction _), Big { negative; _ } -> if negative then 1 else -1

let rec equal a b =
  match a, b with
  | Null, Null -> true
  | Bool x, Bool y -> Bool.equal x y
  | Number x, Number y -> compare_number x y = 0
  | String x, String y -> String.equal x y
  | Array xs, Array ys -> List.equal equal xs ys
  | Object xs, Object ys ->
    List.compare_lengths xs ys = 0
    && List.for_all (fun (name, x) ->
      match List.assoc_opt name ys with
      | Some y -> equal x y
      | None -> false) xs
  | (Null | Bool _ | Number _ | String _ | Array _ | Object _), _ -> false
