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

let holds_digit text =
  String.exists
    (function
      | '0' .. '9' -> true
      | _ -> false)
    text
;;

(* {1 Header values} *)

type opening =
  | Quoted (* right behind the quote sign of an argument, or a line of its own *)
  | Bare
  | Inside_word

(* A header starts a word. In [A=Cookie: x] it is the value of [A], in
   [> Cookie: x] the name of a file, and [x] is the program that runs. [odd] says whether the quote sign right before the name
   is the first of its pair. *)
let opening text i ~odd =
  let rec before_spaces i ~spaced =
    if i > 0 && is_space text.[i - 1] then before_spaces (i - 1) ~spaced:true
    else if starts_at text (i - 2) "\\\n" then before_spaces (i - 2) ~spaced
    else i, spaced
  in
  let after_space i =
    let word, spaced = before_spaces i ~spaced:false in
    word = 0
    ||
    match text.[word - 1] with
    | '\n' | '\r' -> true
    | '\\' | '<' | '>' -> false
    | '|' | '&' -> spaced && not (starts_at text (word - 2) ">" || starts_at text (word - 2) "<")
    | _ -> spaced
  in
  let behind_quote i =
    i > 0
    &&
    match text.[i - 1] with
    | ('"' | '\'') as sign -> starts_at text (i - 2) "\\" || odd sign
    | _ -> false
  in
  let word i = if after_space i then Bare else Inside_word in
  if i = 0 || behind_quote i then Quoted
  else (
    match text.[i - 1] with
    | '\n' | '\r' when after_space i -> Quoted
    | '=' ->
      (* [--header=Cookie: x] is one argument. *)
      let rec back j =
        if j > 0 && i - j < 64 && is_name_char text.[j - 1] then back (j - 1) else j
      in
      let flag = back (i - 1) in
      if not (starts_at text flag "-") then Inside_word
      else if behind_quote flag then Quoted
      else word flag
    | _ -> word i)
;;

let schemes =
  [ "bearer"; "basic"; "token"; "digest"; "oauth"; "negotiate"; "bot"; "dpop"; "apikey"; "key"
  ; "splunk"; "aws4-hmac-sha256"
  ]
;;

let names_scheme word = List.exists (String.equal (String.lowercase_ascii word)) schemes

(* The end of the quote signs at [i], as they stand around a value. *)
let rec quote_signs text i =
  let sign = skip text i (Char.equal '\\') in
  if starts_at text sign "\"" || starts_at text sign "'" then quote_signs text (sign + 1) else i
;;

type value =
  { first : int
  ; past : int
  ; behind : int (* the closing quote signs too *)
  }

let value_at text i =
  let first = quote_signs text i in
  let past = skip text first is_value_char in
  let signs = String.sub text i (first - i) in
  if past = first
     || (not (starts_at text past signs))
     || String.contains (String.sub text first (past - first)) '$'
  then None
  else Some { first; past; behind = past + String.length signs }
;;

(* The end of a quoted text that is no single value. *)
let longest_quoted = 4096

let quoted_end text i =
  let first = quote_signs text i in
  let signs = String.sub text i (first - i) in
  let rec loop j =
    if j >= String.length text || j - first > longest_quoted || is_line_end text.[j] then None
    else if starts_at text j signs then Some (j + String.length signs)
    else loop (j + 1)
  in
  if first = i then None else loop first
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

let is_field_char c = is_name_char c || Char.equal c '.'

(* The [=] of [name=value], when one starts at [i]. *)
let equals_at text i =
  let equals = skip text i is_field_char in
  if equals > i && starts_at text equals "=" then Some equals else None
;;

(* Where the credential starts: behind a scheme ([Bearer x]) or at once. A scheme
   this does not know is one when a single word or a field is left behind it. *)
let credential text ~name from =
  let word = skip text from is_name_char in
  let next = skip text word is_space in
  let is_scheme () =
    names_scheme (String.sub text from (word - from))
    || Option.is_some (equals_at text next)
    || ends_header text ~name (skip text next is_value_char)
  in
  if word > from
     && next > word
     && next < String.length text
     && (is_value_char text.[next] || quote_signs text next > next)
     && is_scheme ()
  then next
  else from
;;

let names_a_file text i =
  List.exists (starts_at text i) [ "/"; "./"; "../"; "~/" ]
;;

(* [; name=value] and [, name=value]: the other cookies, and the fields of a
   signed request. Only the values go. A [;] with no quote around it ends the
   command, and what is behind it is the next one. *)
let rec fields text i ~quoted spans =
  let sign = skip text i is_space in
  if starts_at text sign "," || (quoted && starts_at text sign ";")
  then field text (skip text (sign + 1) is_space) ~quoted spans
  else spans

and field text i ~quoted spans =
  match equals_at text i with
  | None -> spans
  | Some equals ->
    (match value_at text (equals + 1) with
     | Some { first; past; behind } ->
       fields text behind ~quoted
         (if names_a_file text first then spans else (first, past) :: spans)
     | None ->
       (match quoted_end text (equals + 1) with
        | Some behind -> fields text behind ~quoted:false spans
        | None -> spans))
;;

let credential_value text ~quoted start spans =
  match equals_at text start with
  | Some equals when quote_signs text (equals + 1) > equals + 1 -> field text start ~quoted spans
  | Some _ | None ->
    (match value_at text start with
     | Some { first; past; behind } -> fields text behind ~quoted ((first, past) :: spans)
     | None -> spans)
;;

let header_value text ~name ~quoted from spans =
  credential_value text ~quoted (credential text ~name from) spans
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

(* On the reading of [redact_text], so that both find the same headers. *)
let headers text = Re.all header_name (Secret_patterns.with_ascii_words text)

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
           | Quoted -> header_value text ~name:first ~quoted:true from spans
           | Bare -> header_value text ~name:first ~quoted:false from spans
         in
         first, quotes, spans)
      (0, (false, false), [])
      (headers text)
  in
  List.rev spans
;;

(* {1 A bearer token with no header name} *)

(* Where the quoted texts of a command start, behind their quote signs. The marks
   before a [#] of a comment, a [<<], a [$'] or a command inside double quotes
   say nothing about the ones behind it, so the reading ends there. A command
   between backticks has its own quotes, and none of them reaches out of it. *)
let quoted_starts text =
  let len = String.length text in
  let starts_word i =
    i = 0
    ||
    match text.[i - 1] with
    | ' ' | '\t' | '\n' | '\r' | ';' | '&' | '|' | '(' | ')' -> true
    | _ -> false
  in
  let rec behind_backticks i =
    if i >= len then len
    else (
      match text.[i] with
      | '\\' -> behind_backticks (i + 2)
      | '`' -> i + 1
      | _ -> behind_backticks (i + 1))
  in
  let rec outside i starts =
    if i >= len then starts
    else (
      match text.[i] with
      | '\\' -> outside (i + 2) starts
      | '"' -> double (i + 1) ((i + 1) :: starts)
      | '\'' -> single (i + 1) ((i + 1) :: starts)
      | '`' -> outside (behind_backticks (i + 1)) starts
      | '#' when starts_word i -> starts
      | '<' when starts_at text i "<<" -> starts
      | '$' when starts_at text i "$'" -> starts
      | _ -> outside (i + 1) starts)
  and double i starts =
    if i >= len then starts
    else (
      match text.[i] with
      | '\\' -> double (i + 2) starts
      | '"' -> outside (i + 1) starts
      | '`' -> starts
      | '$' when starts_at text i "$(" || starts_at text i "${" -> starts
      | _ -> double (i + 1) starts)
  and single i starts =
    match String.index_from_opt text i '\'' with
    | Some closing -> outside (closing + 1) starts
    | None -> starts
  in
  List.rev (outside 0 [])
;;

(* Where the token of [AUTH="Bearer x1"] starts. The scheme has to stand right behind the quote sign: in
   [A=bearer run1] and [A=""bearer run1] the second word is what runs. A token
   holds a digit, so [Bearer token] in a sentence stays. *)
let quoted_bearer_tokens text =
  let scheme = "bearer" in
  List.filter_map
    (fun start ->
       let past_scheme = start + String.length scheme in
       if past_scheme < String.length text
          && String.equal (String.lowercase_ascii (String.sub text start (String.length scheme))) scheme
       then (
         let from = skip text past_scheme is_space in
         match value_at text from with
         | Some { first; past; behind = _ }
           when from > past_scheme && holds_digit (String.sub text first (past - first)) ->
           Some first
         | Some _ | None -> None)
       else None)
    (quoted_starts text)
;;

(* {1 Keys and URLs} *)

let offsets re text = List.map (fun found -> Re.Group.offset found 0) (Re.all re text)

let is_base64_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '+' | '/' | '=' -> true
  | _ -> false
;;

(* No line of a key but the last is this short, and few commands are this long. *)
let key_line = 40

let key_begin = Re.compile (Secret_patterns.pem_header_or_footer "BEGIN ")
let key_end = Re.compile (Secret_patterns.pem_header_or_footer "END ")
let key_end_here = Re.compile (Re.seq [ Re.start; Secret_patterns.pem_header_or_footer "END " ])

(* The block that starts with the header ending at [from] is a key and nothing
   else: whole lines, one short line behind them at most, and the footer. *)
let is_whole_key text ~from =
  let rec skip_breaks i =
    if starts_at text i "\\n" then skip_breaks (i + 2)
    else if i < String.length text && (is_space text.[i] || is_line_end text.[i])
    then skip_breaks (i + 1)
    else i
  in
  let footer_at i = Re.execp ~pos:i key_end_here text in
  let rec lines i ~behind_a_line =
    let first = skip_breaks i in
    let past = skip text first is_base64_char in
    if past - first >= key_line then lines past ~behind_a_line:true
    else behind_a_line && footer_at (skip_breaks past)
  in
  lines from ~behind_a_line:false
;;

let key_line_re =
  let open Re in
  compile (repn (alt [ rg 'a' 'z'; rg 'A' 'Z'; rg '0' '9'; set "+/=" ]) key_line None)
;;

(* Where the characters of a run start. In printed JSON the first ones can belong
   to an escape: the [n] of [\\n] and the [u001b] of [\\u001b]. *)
let behind_escape text first =
  if not (starts_at text (first - 1) "\\") then first
  else if starts_at text first "u" then first + 5
  else first + 1
;;

(* The lines of a key: behind the header of a block and before its footer. A long
   path looks like one, and it can be what runs. *)
let key_lines text =
  let borders =
    List.map (fun (_, past) -> past, true) (offsets key_begin text)
    @ List.map (fun (first, _) -> first, false) (offsets key_end text)
    |> List.sort compare
  in
  let rec cross borders ~in_block first =
    match borders with
    | (border, opens) :: rest when border <= first -> cross rest ~in_block:opens first
    | _ -> borders, in_block
  in
  let is_path first past =
    let slashes =
      String.fold_left
        (fun n c -> if Char.equal c '/' then n + 1 else n)
        0
        (String.sub text first (past - first))
    in
    starts_at text first "/" && slashes >= 3
  in
  let _, _, lines =
    List.fold_left
      (fun (borders, in_block, lines) (first, past) ->
         let borders, in_block = cross borders ~in_block first in
         let first = behind_escape text first in
         let is_line = in_block && past - first >= key_line && not (is_path first past) in
         borders, in_block, if is_line then (first, past) :: lines else lines)
      (borders, false, [])
      (offsets key_line_re text)
  in
  List.rev lines
;;

(* A user and a password without a sign a shell reads. *)
let plain_url_credential_re =
  let open Re in
  let plain extra = alt [ rg 'a' 'z'; rg 'A' 'Z'; rg '0' '9'; set ("-._~%!*+,=" ^ extra) ] in
  compile (seq [ str "://"; rep (plain ""); char ':'; rep1 (plain ":@"); char '@' ])
;;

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

(* [https://u:$(run)@h], [https://a:b;run;c@d] and [https://a:b;run$IFS@h]. One [&] or [;]
   alone is a sign in a password: what is behind it goes on to the host. *)
let substitution = Re.compile (Re.str "$(")

let holds_a_command credential =
  let dividers =
    String.fold_left
      (fun n -> function ';' | '&' -> n + 1 | _ -> n)
      0
      credential
  in
  dividers >= 2
  || (dividers = 1 && String.contains credential '$')
  || Re.execp substitution credential
;;

(* The token of each [Bearer x1], on the reading of [redact_text]. *)
let bearer_tokens text =
  List.map
    (fun found -> Re.Group.stop found 1, Re.Group.stop found 0)
    (Re.all Secret_patterns.bearer_token_re (Secret_patterns.with_ascii_words text))
;;

(* Where [redact_text] would mask on into the command: it takes a header to the
   end of its line, a key block with no end to the end of the text, [$(..)] as
   part of a password, and in [A=bearer run1] the program that runs. It does not
   see a name cut at one of these. [shows] picks the URL passwords to show. *)
let seams ~shows text =
  let bearers = List.map fst (bearer_tokens text) in
  let headers = List.map (fun found -> Re.Group.start found 1) (headers text) in
  let keys =
    List.filter_map
      (fun (first, past) -> if is_whole_key text ~from:past then None else Some (first + 1))
      (offsets key_begin text)
  in
  let urls =
    List.filter_map
      (fun (first, past) ->
         if shows (String.sub text first (past - first)) then Some (first + 1) else None)
      (offsets Secret_patterns.url_credential_re text)
  in
  List.sort_uniq Int.compare (bearers @ headers @ keys @ urls)
;;

module Positions = Set.Make (Int)

(* The quotes are read in [text] as it is: a mask can take the [#] or the quote
   sign that tells what is quoted. The token goes after [redact_text] has seen it
   whole, for a known secret can go on where a token ends. *)
let redact_between ~seams ~header_values ~redact_text text =
  let tokens = Positions.of_list (quoted_bearer_tokens text) in
  let cuts = Positions.elements (Positions.union tokens (Positions.of_list (seams text))) in
  let part from past =
    let shown = redact_text (String.sub text from (past - from)) in
    if Positions.mem from tokens
    then cover shown [ 0, skip shown 0 is_value_char ]
    else shown
  in
  let reversed, last =
    List.fold_left (fun (parts, from) cut -> part from cut :: parts, cut) ([], 0) cuts
  in
  let rest = part last (String.length text) in
  let text = String.concat "" (List.rev (rest :: reversed)) in
  let text = cover text (offsets plain_url_credential_re text) in
  let text = cover text (key_lines text) in
  cover text (header_values text)
;;

let redact ~redact_text text =
  redact_between ~seams:(seams ~shows:holds_a_command) ~header_values ~redact_text text
;;

(* {1 A text that is read and not run} *)

(* A word behind a header name that is no secret: one with no letter or digit of
   ASCII, as in [Cookie: 작은 파일], and the name of a scheme, as in
   [Authorization: Bearer <token>]. *)
let is_plain_word text (first, past) =
  let word = String.sub text first (past - first) in
  names_scheme word || not (String.exists Secret_patterns.is_word_char word)
;;

let is_token_char = function
  | '-' | '.' | '_' | '~' -> true
  | c -> is_base64_char c
;;

(* The values behind a header name, the last one first. The first word goes. The
   second one goes too when it can be the credential of a scheme: behind the name of
   one, as [name=value], as a token with a digit ([KakaoAK 1a2b]) and as the last
   word of the header. *)
let prose_header_value text ~name from =
  let from =
    match value_at text from with
    | Some _ -> from
    | None -> quote_signs text from (* [cookie: "a=b; c=d"] *)
  in
  let past = skip text from is_name_char in
  let next = skip text past is_space in
  let is_credential () =
    let scheme = String.sub text from (past - from) in
    let behind = skip text next is_value_char in
    let word = String.sub text next (behind - next) in
    names_scheme scheme
    || Option.is_some (equals_at text next)
    || (holds_digit word && String.for_all is_token_char word)
    || ends_header text ~name behind
  in
  if past > from
     && next > past
     && next < String.length text
     && is_value_char text.[next]
     && is_credential ()
  then credential_value text ~quoted:true next [ from, past ]
  else credential_value text ~quoted:true from []
;;

(* No word behind a name is a program here, so a name counts wherever it stands:
   [> Cookie: x] of a log, [(Cookie: x)]. Each is read up to the next one, so that
   a text full of names takes no longer than another of its length. *)
let prose_header_values text =
  let rec read spans = function
    | [] -> List.rev spans
    | (first, from) :: later ->
      let past =
        match later with
        | (next, _) :: _ -> next
        | [] -> String.length text
      in
      let start = Int.max 0 (first - 1) in
      let own = String.sub text start (past - start) in
      let values =
        prose_header_value own ~name:(first - start) (from - start)
        |> List.filter (fun value -> not (is_plain_word own value))
        |> List.map (fun (first, past) -> first + start, past + start)
      in
      read (values @ spans) later
  in
  read [] (List.map (fun found -> Re.Group.offset found 0) (headers text))
;;

let variable_password =
  let open Re in
  let name = rep1 (alt [ rg 'a' 'z'; rg 'A' 'Z'; rg '0' '9'; char '_' ]) in
  compile (seq [ str ":$"; name; char '@'; stop ])
;;

(* [://bot:$TOKEN@] and [://bot:$(token)@] say where the password is, and hold none. *)
let names_a_password credential =
  Re.execp variable_password credential || Re.execp substitution credential
;;

let redact_prose ~redact_text text =
  (* What [redact_text] leaves whole holds nothing to mask here. *)
  if String.equal (redact_text text) text then text
  else (
    let text =
      redact_between
        ~seams:(seams ~shows:names_a_password)
        ~header_values:prose_header_values
        ~redact_text
        text
    in
    cover text (bearer_tokens text))
;;

let redact_strings ~on_string json =
  Command_secret_mask.mask_values ~names_secret:Secret_patterns.is_sensitive_key json
  |> Secret_patterns.redact_json_by ~masks_key:(Fun.const false) ~on_string
;;

let redact_json ~redact_text json = redact_strings ~on_string:(redact ~redact_text) json

let redact_arguments ~redact_text arguments =
  match Yojson.Safe.from_string arguments with
  | exception Yojson.Json_error _ -> redact ~redact_text arguments
  | json -> redact_json ~redact_text json |> Yojson.Safe.to_string |> redact ~redact_text
;;
