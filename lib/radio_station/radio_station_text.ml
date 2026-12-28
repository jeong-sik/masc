module Json = Addon_records.Json

open Result.Syntax

let lower_or_digit = function 'a' .. 'z' | '0' .. '9' -> true | _ -> false
let letter_or_digit = function 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' -> true | _ -> false
let key_character c = letter_or_digit c || Char.equal c '_' || Char.equal c '-'
let hexadecimal = function '0' .. '9' | 'a' .. 'f' -> true | _ -> false

let exactly length holds value = String.length value = length && String.for_all holds value

let handle value =
  let rest c = key_character c || Char.equal c '.' in
  if value <> "" && String.length value <= 63 && letter_or_digit value.[0] && String.for_all rest value
     && not (Json.contains value ~sub:"..")
  then Ok value
  else Error "is not a Keeper's name"

let slug value =
  let group part = part <> "" && String.for_all lower_or_digit part in
  if String.length value <= 64 && List.for_all group (String.split_on_char '-' value) then Ok value
  else Error "takes lowercase letters, digits and hyphens"

(* The caller has checked that the text is UTF-8. *)
let scalars text =
  let rec from index kept =
    if index >= String.length text then List.rev kept
    else
      let decoded = String.get_utf_8_uchar text index in
      from (index + Uchar.utf_decode_length decoded) (Uchar.utf_decode_uchar decoded :: kept) in
  from 0 []

let beginning ~most text =
  let rec ends left index =
    if left = 0 || index >= String.length text then index
    else ends (left - 1) (index + Uchar.utf_decode_length (String.get_utf_8_uchar text index)) in
  String.sub text 0 (ends most 0)

let folded text =
  let kept = Buffer.create (String.length text) in
  List.iter (fun scalar ->
    match Uucp.Case.Fold.fold scalar with
    | `Self -> Buffer.add_utf_8_uchar kept scalar
    | `Uchars folded -> List.iter (Buffer.add_utf_8_uchar kept) folded) (scalars text);
  Buffer.contents kept

let unprintable scalar = match Uucp.Gc.general_category scalar with
  | `Cc | `Cf | `Cn | `Co | `Cs -> true
  | `Ll | `Lm | `Lo | `Lt | `Lu | `Mc | `Me | `Mn | `Nd | `Nl | `No | `Pc | `Pd | `Pe | `Pf | `Pi | `Po | `Ps
  | `Sc | `Sk | `Sm | `So | `Zl | `Zp | `Zs -> false

let letter_or_number scalar = match Uucp.Gc.general_category scalar with
  | `Ll | `Lm | `Lo | `Lt | `Lu -> true
  | `Cc | `Cf | `Cn | `Co | `Cs | `Mc | `Me | `Mn | `Nd | `Nl | `No | `Pc | `Pd | `Pe | `Pf | `Pi | `Po | `Ps
  | `Sc | `Sk | `Sm | `So | `Zl | `Zp | `Zs ->
    (match Uucp.Num.numeric_type scalar with
     | `De | `Di | `Nu -> true
     | `None -> false)

let digit scalar = match Uucp.Gc.general_category scalar with
  | `Nd -> true
  | `Cc | `Cf | `Cn | `Co | `Cs | `Ll | `Lm | `Lo | `Lt | `Lu | `Mc | `Me | `Mn | `Nl | `No | `Pc | `Pd | `Pe
  | `Pf | `Pi | `Po | `Ps | `Sc | `Sk | `Sm | `So | `Zl | `Zp | `Zs -> false

let plain ~most value =
  if not (String.is_valid_utf_8 value) then Error "is not UTF-8 text"
  else
    let before = scalars value in
    let too_long () = Error (Printf.sprintf "takes at most %d characters" most) in
    if List.compare_length_with before most > 0 then too_long ()
    else if Json.is_blank value || List.exists unprintable before then
      Error "must be one line of visible text"
    else
      let written = Uunf_string.normalize_utf_8 `NFC (Json.stripped value) in
      (* NFC can also expand a character. Stored text has to pass this
         same reader again on the next load. *)
      if not (String.equal value written) && List.compare_length_with (scalars written) most > 0
      then too_long () else Ok written

(* Nine digits with at most one blank or hyphen between two of them. *)
let telephone scalars =
  let joins scalar = Uchar.equal scalar (Uchar.of_char ' ') || Uchar.equal scalar (Uchar.of_char '-') in
  let rec from run ~after_digit = function
    | scalar :: rest ->
      if digit scalar then run = 8 || from (run + 1) ~after_digit:true rest
      else if after_digit && joins scalar then from run ~after_digit:false rest
      else from 0 ~after_digit:false rest
    | [] -> false in
  from 0 ~after_digit:false scalars

let key_length = 44

let holds_a_key text =
  let rec from index run =
    run = key_length
    || (index < String.length text && from (index + 1) (if key_character text.[index] then run + 1 else 0)) in
  from 0 0

let one_line ?(tabs = false) value =
  let breaks = function '\r' | '\n' | ' ' -> true | '\t' -> tabs | _ -> false in
  let kept = Buffer.create (String.length value) in
  let blank = ref false in
  String.iter (fun c ->
    if not (breaks c) then Buffer.add_char kept c
    else if not !blank then Buffer.add_char kept ' ';
    blank := breaks c) value;
  Json.stripped (Buffer.contents kept)

let spoken ~most value =
  let* phrase = plain ~most (one_line value) in
  let lowercase = String.lowercase_ascii phrase in
  let has sub = Json.contains lowercase ~sub in
  if List.exists has [ "://"; "www."; "/users/"; "/home/"; "**"; "<"; ">"; "["; "]" ]
     || telephone (scalars phrase) || holds_a_key phrase
  then Error "must be natural spoken words without addresses, file paths or markup"
  else Ok phrase

let most_in_an_address = 2048

let https_url said =
  let value = Json.stripped said in
  let scheme = "https://" in
  let refused = Error "must be an https:// address" in
  let length = String.length scheme in
  if not (String.is_valid_utf_8 said) || List.compare_length_with (scalars said) most_in_an_address > 0
     || not (String.starts_with ~prefix:scheme (String.lowercase_ascii value))
  then refused
  else
    let rest = String.sub value length (String.length value - length) in
    let ends = function '/' | '?' | '#' -> true | _ -> false in
    let host = match Seq.find_index ends (String.to_seq rest) with
      | Some index -> String.sub rest 0 index
      | None -> rest in
    let odd scalar = unprintable scalar || Uucp.White.is_white_space scalar in
    let refused_in_host = function '@' | '[' | ']' -> true | _ -> false in
    if host = "" || String.exists refused_in_host host || List.exists odd (scalars value) then refused
    else Ok value

let sha256 value =
  if exactly 64 hexadecimal value then Ok value else Error "must be a SHA-256 digest"

let is_video = exactly 11 key_character

let video_id value = if is_video value then Ok value else Error "must be a YouTube video ID"

let after prefix value =
  if String.starts_with ~prefix value then
    let length = String.length prefix in
    Some (String.sub value length (String.length value - length))
  else None

(* 255 bytes of a file name, less ".json". *)
let supertonic_length = 250

let supertonic_voice value =
  let opens c = letter_or_digit c || Char.equal c '_' in
  if value <> "" && String.length value <= supertonic_length && opens value.[0] && String.for_all key_character value
  then Ok value
  else Error "must be a Supertonic preset name without a leading dash"

let port_length = 63

(* The text between hyphens and underscores at either end, or [p] when
   nothing is left. *)
let trimmed text =
  let edge c = Char.equal c '-' || Char.equal c '_' in
  let rec first index = if index < String.length text && edge text.[index] then first (index + 1) else index in
  let rec last index = if index > 0 && edge text.[index - 1] then last (index - 1) else index in
  let from = first 0 and upto = last (String.length text) in
  if from >= upto then "p" else String.sub text from (upto - from)

let port prefix participant =
  let* prefix = slug prefix in
  let* participant = handle participant in
  let direct = prefix ^ "-" ^ participant in
  let carried c = lower_or_digit c || Char.equal c '_' || Char.equal c '-' in
  if String.length direct <= port_length && String.for_all carried direct then Ok direct
  else
    (* A name holds letters, digits, [_], [-] and [.], and never two dots in a
       row, so only a dot is replaced. *)
    let undotted = String.map (fun c -> if Char.equal c '.' then '-' else c) participant in
    let folded = trimmed (String.lowercase_ascii undotted) in
    match Json.digest (`List [ `String "radio-binding-v1"; `String prefix; `String participant ]) with
    | Error reason -> Error (Json.describe reason)
    | Ok digest ->
      let suffix = String.sub digest 0 10 in
      let room = max 1 (port_length - String.length prefix - String.length suffix - 2) in
      Ok (String.concat "-" [ prefix; String.sub folded 0 (min room (String.length folded)); suffix ])

let most_ports = 65_535

let has_a_place url =
  let ends = function '/' | '?' | '#' -> true | _ -> false in
  match Option.map String.to_seq (after "https://" (String.lowercase_ascii url)) with
  | None -> false
  | Some rest ->
    match String.split_on_char ':' (String.of_seq (Seq.take_while (fun c -> not (ends c)) rest)) with
    | [ host ] | [ host; "" ] -> host <> ""
    | [ host; port ] ->
      let digits = String.for_all (function '0' .. '9' -> true | _ -> false) port in
      let number = if digits then int_of_string_opt port else None in
      host <> "" && Option.fold number ~none:false ~some:(fun port -> 0 < port && port <= most_ports)
    | _ -> false

let https_address value =
  let* url = https_url value in
  if has_a_place url then Ok url else Error "An HTTPS address needs a host and a valid port"
