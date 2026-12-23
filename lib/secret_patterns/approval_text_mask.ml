let mask = "[REDACTED]"

let is_space = function
  | ' ' | '\t' -> true
  | _ -> false
;;

let is_line_end = function
  | '\n' | '\r' -> true
  | _ -> false
;;

let is_name_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' -> true
  | _ -> false
;;

(* What a header value is made of. All others can end the command, open or close
   a quote, or divide one value from the next. *)
let is_value_char = function
  | ' ' | '\t' | '\n' | '\r' | ';' | '&' | '|' | '<' | '>' | '(' | ')' | '`' | '"' | '\'' | '\\'
  | ',' -> false
  | _ -> true
;;

let starts_at text i prefix =
  let len = String.length prefix in
  i >= 0 && i + len <= String.length text && String.equal (String.sub text i len) prefix
;;

let rec skip text i accepts =
  if i < String.length text && accepts text.[i] then skip text (i + 1) accepts else i
;;

(* {1 Header values} *)

type opening =
  | Opens_word
  | Inside_word

(* A header starts a word. In [A=Cookie: x] it is the value of [A], in
   [> Cookie: x] the name of a file, and [x] is the program that runs. [odd] says whether the quote sign right before the name
   is the first of its pair. *)
let opening text i ~odd =
  let after_space i =
    let rec past_spaces i = if i > 0 && is_space text.[i - 1] then past_spaces (i - 1) else i in
    i = 0
    || is_line_end text.[i - 1]
    || (is_space text.[i - 1]
        &&
        let word = past_spaces i in
        word = 0
        ||
        match text.[word - 1] with
        | '\\' | '<' | '>' -> false
        | _ -> true)
  in
  let opens =
    after_space i
    ||
    match text.[i - 1] with
    | ('"' | '\'') as sign -> starts_at text (i - 2) "\\" || odd sign
    | '=' ->
      (* [--header=Cookie: x] is one argument. *)
      let rec back j =
        if j > 0 && i - j < 64 && is_name_char text.[j - 1] then back (j - 1) else j
      in
      let flag = back (i - 1) in
      starts_at text flag "-"
      && (after_space flag || Char.equal text.[flag - 1] '"' || Char.equal text.[flag - 1] '\'')
    | _ -> false
  in
  if opens then Opens_word else Inside_word
;;

let schemes =
  [ "bearer"; "basic"; "token"; "digest"; "negotiate"; "bot"; "dpop"; "apikey"; "key"; "splunk"
  ; "aws4-hmac-sha256"
  ]
;;

(* A value as [first, past], with the quote signs around it left out. *)
let value_at text i =
  let first = skip text i (function '"' | '\'' | '\\' -> true | _ -> false) in
  let past = skip text first is_value_char in
  let opened = String.sub text i (first - i) in
  if past = first || not (starts_at text past opened) then None
  else if String.contains (String.sub text first (past - first)) '$' then None
  else Some (first, past)
;;

(* The header at [name] is all of a quoted argument or of a line, and that ends
   at [i]. *)
let ends_header text ~name i =
  let at_line_end = i = String.length text || is_line_end text.[i] in
  if name = 0 || is_line_end text.[name - 1] then at_line_end
  else (
    match text.[name - 1] with
    | ('"' | '\'') as sign ->
      (not at_line_end) && (Char.equal text.[i] sign || Char.equal text.[i] '\\')
    | _ -> false)
;;

(* The credential behind a scheme ([Bearer x]), or the first word. A scheme this
   does not know is one when a single word is left in the header. *)
let credential text ~name from =
  let word = skip text from is_name_char in
  let next = skip text word is_space in
  let is_scheme () =
    let scheme = String.lowercase_ascii (String.sub text from (word - from)) in
    List.exists (String.equal scheme) schemes
    || ends_header text ~name (skip text next is_value_char)
  in
  if word > from
     && next > word
     && next < String.length text
     && is_value_char text.[next]
     && is_scheme ()
  then value_at text next
  else value_at text from
;;

let names_a_file text i =
  List.exists (starts_at text i) [ "/"; "./"; "../"; "~/" ]
;;

(* [; name=value] and [, name=value] behind the first value: the other cookies,
   and the fields of a signed request. Only the values go, so a command behind
   the header is not one of them. *)
let rec fields text i spans =
  let sign = skip text i is_space in
  let name = skip text (sign + 1) is_space in
  let equals = skip text name is_name_char in
  if (starts_at text sign ";" || starts_at text sign ",")
     && equals > name
     && starts_at text equals "="
  then (
    match value_at text (equals + 1) with
    | None -> spans
    | Some (first, past) ->
      fields text past (if names_a_file text first then spans else (first, past) :: spans))
  else spans
;;

let header_name =
  let open Re in
  seq
    [ bow
    ; no_case (alt (List.map str Secret_patterns.sensitive_header_names))
    ; group (seq [ rep (set " \t"); char ':'; rep (set " \t") ])
    ]
  |> compile
;;

let header_values text =
  let rec count i past (double, single) =
    if i >= past then double, single
    else (
      let escaped = starts_at text (i - 1) "\\" in
      count (i + 1) past
        (match text.[i] with
         | '"' when not escaped -> not double, single
         | '\'' when not escaped -> double, not single
         | _ -> double, single))
  in
  let _, _, spans =
    List.fold_left
      (fun (seen, quotes, spans) found ->
         let first, from = Re.Group.offset found 0 in
         let ((double, single) as quotes) = count seen first quotes in
         let odd = function '"' -> double | _ -> single in
         let spans =
           match opening text first ~odd with
           | Inside_word -> spans
           | Opens_word ->
             (match credential text ~name:first from with
              | None -> spans
              | Some (first, past) -> fields text past ((first, past) :: spans))
         in
         first, quotes, spans)
      (0, (false, false), [])
      (Re.all header_name text)
  in
  List.rev spans
;;

(* {1 Keys and URLs} *)

let is_base64_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '+' | '/' | '=' -> true
  | _ -> false
;;

(* No line of a key but the last is this short, and few commands are this long. *)
let key_line = 40

let key_begin = Re.compile (Secret_patterns.pem_header_or_footer "BEGIN ")
let key_end_here = Re.compile (Re.seq [ Re.start; Secret_patterns.pem_header_or_footer "END " ])

(* The block that starts with the header ending at [from] is a key and nothing
   else: whole lines, at most one short line behind them, and the footer. *)
let is_whole_key text ~from =
  let rec skip_breaks i =
    if starts_at text i "\\n" then skip_breaks (i + 2)
    else if i < String.length text && (is_space text.[i] || is_line_end text.[i])
    then skip_breaks (i + 1)
    else i
  in
  let rec lines i ~short =
    let first = skip_breaks i in
    let past = skip text first is_base64_char in
    if past = first then Re.execp ~pos:first key_end_here text
    else (not short) && lines past ~short:(past - first < key_line)
  in
  lines from ~short:false
;;

let key_line_re =
  let open Re in
  compile (repn (alt [ rg 'a' 'z'; rg 'A' 'Z'; rg '0' '9'; set "+/=" ]) key_line None)
;;

(* A user and a password without a sign a shell reads. *)
let plain_url_credential_re =
  let open Re in
  let plain extra = alt [ rg 'a' 'z'; rg 'A' 'Z'; rg '0' '9'; set ("-._~%!*+,=" ^ extra) ] in
  compile (seq [ str "://"; rep (plain ""); char ':'; rep1 (plain ":@"); char '@' ])
;;

let offsets re text = List.map (fun found -> Re.Group.offset found 0) (Re.all re text)

(* {1 One text} *)

let cover text spans =
  let out = Buffer.create (String.length text) in
  let past =
    List.fold_left
      (fun position (first, past) ->
         if first < position then position
         else (
           Buffer.add_substring out text position (first - position);
           Buffer.add_string out mask;
           past))
      0
      spans
  in
  Buffer.add_substring out text past (String.length text - past);
  Buffer.contents out
;;

(* Where [redact_text] would mask on into the command: it takes a header to the
   end of its line, a key block with no end to the end of the text, and [$(..)]
   as part of a password. It does not see a name cut at one of these. *)
let seams text =
  let headers = List.map (fun found -> Re.Group.start found 1) (Re.all header_name text) in
  let keys =
    List.filter_map
      (fun (first, past) -> if is_whole_key text ~from:past then None else Some (first + 1))
      (offsets key_begin text)
  in
  let urls =
    List.filter_map
      (fun (first, past) ->
         let has_shell_sign =
           String.exists
             (function '$' | '&' | '\'' | '(' | ')' | ';' -> true | _ -> false)
             (String.sub text first (past - first))
         in
         if has_shell_sign then Some (first + 1) else None)
      (offsets Secret_patterns.url_credential_re text)
  in
  List.sort_uniq Int.compare (headers @ keys @ urls)
;;

let redact ~redact_text text =
  let cuts = seams text in
  let reversed, last =
    List.fold_left
      (fun (parts, from) cut -> redact_text (String.sub text from (cut - from)) :: parts, cut)
      ([], 0)
      cuts
  in
  let rest = redact_text (String.sub text last (String.length text - last)) in
  let text = String.concat "" (List.rev (rest :: reversed)) in
  let text = cover text (offsets plain_url_credential_re text) in
  let text = if Re.execp key_begin text then cover text (offsets key_line_re text) else text in
  cover text (header_values text)
;;

let redact_json ~redact_text json =
  Secret_patterns.redact_json_with ~on_string:(redact ~redact_text) json
;;

let redact_arguments ~redact_text arguments =
  match Yojson.Safe.from_string arguments with
  | exception Yojson.Json_error _ -> redact ~redact_text arguments
  | json -> redact_json ~redact_text json |> Yojson.Safe.to_string |> redact ~redact_text
;;
