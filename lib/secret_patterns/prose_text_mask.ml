let mask = "[REDACTED]"

(* {1 Signs} *)

let is_letter = function
  | 'a' .. 'z' | 'A' .. 'Z' -> true
  | _ -> false
;;

let is_digit = function
  | '0' .. '9' -> true
  | _ -> false
;;

let is_alnum c = is_letter c || is_digit c
let is_other_script c = Char.code c >= 0x80
let is_text c = is_alnum c || is_other_script c
let is_slash = Char.equal '\\'

let is_quote = function
  | '"' | '\'' | '`' -> true
  | _ -> false
;;

(* A dump of an environment divides its entries with a NUL. *)
let is_line_end = function
  | '\n' | '\r' | '\000' -> true
  | _ -> false
;;

let is_blank c = Char.code c <= 0x20 || Char.equal c '\127'

let rec equal_from text i part k =
  k = String.length part || (Char.equal text.[i + k] part.[k] && equal_from text i part (k + 1))
;;

let starts_at text i part =
  i >= 0 && i + String.length part <= String.length text && equal_from text i part 0
;;

let rec skip text i ~stop accepts =
  if i < stop && accepts text.[i] then skip text (i + 1) ~stop accepts else i
;;

(* Where the slashes start that end at [i]. *)
let rec slashes_before text i =
  if starts_at text (i - 1) "\\" then slashes_before text (i - 1) else i
;;

(* In printed JSON a line end is written [\\n]. *)
let past_written text i ~stop names =
  let letter = skip text i ~stop is_slash in
  if letter > i && letter < stop && names text.[letter] then letter + 1 else i
;;

let past_written_blank text i ~stop =
  past_written text i ~stop (function
    | 'n' | 'r' | 't' -> true
    | _ -> false)
;;

let rec past_written_line_ends text i ~stop =
  let behind =
    past_written text i ~stop (function
      | 'n' | 'r' -> true
      | _ -> false)
  in
  if behind > i then past_written_line_ends text behind ~stop else i
;;

(* {1 One text} *)

let offsets re text = List.map (fun found -> Re.Group.offset found 0) (Re.all re text)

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

(* {1 Private keys} *)

let key_begin = Re.compile (Secret_patterns.pem_header_or_footer "BEGIN ")
let key_end = Re.compile (Secret_patterns.pem_header_or_footer "END ")

let is_key_char = function
  | '+' | '/' | '=' -> true
  | c -> is_alnum c
;;

(* No line of a key but the last is this short, and few commands are this long. *)
let key_line = 40

(* Between the first line of a key and its last one this is enough. *)
let key_part = 16

let is_path text ~first ~past =
  let rec count i n =
    if i >= past then n else count (i + 1) (if Char.equal text.[i] '/' then n + 1 else n)
  in
  starts_at text first "/" && count first 0 >= 3
;;

let rec holds_a_key text i ~stop ~least =
  let first = skip text i ~stop (fun c -> not (is_key_char c)) in
  let past = skip text first ~stop is_key_char in
  first < stop
  && ((past - first >= least && not (is_path text ~first ~past))
      || holds_a_key text past ~stop ~least)
;;

(* From the line that starts a key to the one that ends it, or to the end of the text.
   Where no key is between them, the lines are only named. *)
let key_blocks text =
  let len = String.length text in
  let rec read i blocks =
    match Re.exec_opt ~pos:i key_begin text with
    | None -> blocks
    | Some found ->
      let first, from = Re.Group.offset found 0 in
      let block ~stop ~past ~least =
        if holds_a_key text from ~stop ~least then (first, past) :: blocks else blocks
      in
      (match Re.exec_opt ~pos:from key_end text with
       | None -> block ~stop:len ~past:len ~least:key_line
       | Some found ->
         let stop, past = Re.Group.offset found 0 in
         read past (block ~stop ~past ~least:key_part))
  in
  List.rev (read 0 [])
;;

(* {1 Headers} *)

type header =
  { name : int
  ; name_stop : int
  ; value : int (* behind the colon and the blanks around it *)
  }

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
let headers text =
  Re.all header_name (Secret_patterns.with_ascii_words text)
  |> List.map (fun found ->
    let name_stop, value = Re.Group.offset found 1 in
    { name = Re.Group.start found 0; name_stop; value })
;;

let schemes =
  [ "bearer"; "basic"; "token"; "digest"; "oauth"; "negotiate"; "bot"; "dpop"; "apikey"; "key"
  ; "splunk"; "aws4-hmac-sha256"
  ]
;;

let names_scheme word = List.exists (String.equal (String.lowercase_ascii word)) schemes

(* {2 Where a value ends} *)

(* Where [sign], a quote sign with the slashes in front of it, closes the text that goes
   on at [i]. With [escapes], one more slash in front of it takes its meaning away. *)
let rec closing text i ~stop ~sign ~escapes =
  let slashes = String.length sign - 1 in
  let quote = skip text i ~stop (fun c -> not (Char.equal c sign.[slashes])) in
  if quote >= stop then stop
  else (
    let first = quote - slashes in
    let run = slashes_before text quote in
    let closes = first >= i && (run = first || (run < first && not escapes)) in
    if closes then first else closing text (quote + 1) ~stop ~sign ~escapes)
;;

(* Whether a word goes on behind a closing quote sign. An unknown sign says that it does,
   for the longer value is the one to mask. *)
let goes_on text i ~stop =
  i < stop
  && (match text.[i] with
      | ',' | ';' | ')' | ']' | '}' | '<' | '>' | '|' | '&' | '+' -> false
      | c -> not (is_blank c))
  && past_written_blank text i ~stop = i
;;

(* The end of the word whose quoted part goes on at [i], in front of the sign that closes
   it. A shell joins the parts of ['a'\\''b'"c"], and so does a careless log that writes
   [a="b"] in double quotes. Where the next sign closes the text [around] this one, as in
   [`-H 'a'` and more], the word ends too. *)
let rec quoted_part text i ~stop ~sign ~around ~escapes =
  let closed =
    closing text i ~stop ~sign ~escapes:(escapes || not (String.equal sign "'"))
  in
  let behind = closed + String.length sign in
  if closed = stop
     || (not (goes_on text behind ~stop))
     || Char.equal text.[behind] '`'
     || List.exists (Char.equal text.[behind]) around
  then closed
  else bare_part text behind ~stop ~around ~escapes

and bare_part text i ~stop ~around ~escapes =
  if not (goes_on text i ~stop) then min i stop
  else if is_quote text.[i]
  then quoted_part text (i + 1) ~stop ~sign:(String.make 1 text.[i]) ~around ~escapes
  else (
    let past =
      if is_slash text.[i]
      then (
        let past = skip text i ~stop is_slash in
        if (past - i) mod 2 = 1 then past + 1 else past)
      else if starts_at text i mask
      then i + String.length mask
      else i + 1
    in
    bare_part text past ~stop ~around ~escapes)
;;

(* A slash in front of a single quote is a character of the text in ['a\\'], and takes the
   sign away in [$'a\\'b'] and in other languages. *)
let quoted_past choose text i ~stop ~sign ~around =
  choose
    (quoted_part text i ~stop ~sign ~around ~escapes:false)
    (quoted_part text i ~stop ~sign ~around ~escapes:true)
;;

let shortest_quoted_past = quoted_past min
let longest_quoted_past = quoted_past max

(* The other signs that are open where [sign] is. One with a slash is not counted. *)
let around sign open_quotes =
  List.filter (fun other -> not (String.equal sign (String.make 1 other))) open_quotes
;;

(* A blank ends the argument, except after [;] or [,] or when escaped,
   as in [-H Authorization:Bearer\ token h/x]. *)
let rec argument_past text i ~stop =
  if i >= stop
     || (is_blank text.[i]
         && (i - slashes_before text i) mod 2 = 0
         &&
         match text.[i - 1] with
         | ';' | ',' -> false
         | _ -> true)
  then i
  else argument_past text (i + 1) ~stop
;;

(* [-H Cookie:x] and [--header=Cookie:x] *)
let follows_header_flag text i =
  i > 0
  && (match text.[i - 1] with
      | ' ' | '=' -> true
      | _ -> false)
  && List.exists (fun flag -> starts_at text (i - 1 - String.length flag) flag) [ "-H"; "--header" ]
;;

(* The end of the value of [header] in its line, which ends at [stop]: of its quoted text,
   of the text it stands in, or else [bare_past], of a value with no quote sign.
   [open_quotes] are the signs that are open in front of it. *)
let value_past text header ~stop ~open_quotes ~bare_past =
  let is_open sign = List.exists (Char.equal sign) open_quotes in
  let quote = skip text header.value ~stop is_slash in
  if header.name > 0 && is_quote text.[header.name - 1]
  then (
    let first = slashes_before text (header.name - 1) in
    let sign = String.sub text first (header.name - first) in
    longest_quoted_past text header.value ~stop ~sign ~around:(around sign open_quotes))
  else if quote < stop
          && is_quote text.[quote]
          && not (quote = header.value && is_open text.[quote])
  then (
    let sign = String.sub text header.value (quote + 1 - header.value) in
    longest_quoted_past text (quote + 1) ~stop ~sign ~around:open_quotes)
  else
    (* A sign is looked for up to where the value ends without it. Else one that nothing
       closes is looked for in all the rest of a long line, and again at every name. *)
    List.fold_left
      (fun past sign ->
         let sign = String.make 1 sign in
         longest_quoted_past text header.value ~stop:past ~sign ~around:(around sign open_quotes))
      (bare_past ())
      open_quotes
;;

(* The quote signs that are open at [stop]. None is open at the start of a line. A single
   one behind a letter opens nothing, and between two letters it closes nothing: it is an
   apostrophe. *)
let rec quotes_open_at text i ~stop open_quotes =
  if i >= stop then open_quotes
  else (
    let is_text_at i = i >= 0 && i < String.length text && is_text text.[i] in
    let is_apostrophe = Char.equal text.[i] '\'' && is_text_at (i - 1) in
    quotes_open_at text (i + 1) ~stop
      (match text.[i] with
       | c when is_line_end c -> []
       | sign when is_quote sign && not (starts_at text (i - 1) "\\") ->
         if List.exists (Char.equal sign) open_quotes
         then if is_apostrophe && is_text_at (i + 1) then open_quotes
              else around (String.make 1 sign) open_quotes
         else if is_apostrophe then open_quotes
         else sign :: open_quotes
       | _ -> open_quotes))
;;

(* Behind a line end that is written [\\n] the next header can stand, or the end of the
   text. Else it is a character of the value. *)
let ends_a_header text i ~stop =
  let quote = skip text i ~stop is_slash in
  let name_stop = skip text i ~stop (fun c -> is_alnum c || Char.equal c '-') in
  let colon = skip text name_stop ~stop is_blank in
  i = stop
  || (quote < stop && is_quote text.[quote])
  || (is_letter text.[i] && colon < stop && Char.equal text.[colon] ':')
;;

let rec before_next_header text i ~stop =
  if i >= stop then stop
  else (
    let behind = past_written_line_ends text i ~stop in
    if behind > i && ends_a_header text behind ~stop
    then i
    else if behind > i
    then before_next_header text behind ~stop
    else
      before_next_header text
        (if is_slash text.[i] then skip text i ~stop is_slash else i + 1)
        ~stop)
;;

(* {2 The words of a value} *)

let closing_of = function
  | '<' -> Some '>'
  | '{' -> Some '}'
  | '[' -> Some ']'
  | '%' -> Some '%'
  | _ -> None
;;

(* [${{ a.b }}] has two of a kind. *)
let longest_bracket = 3

(* A random value soon has a letter behind a digit. A name hardly ever has. *)
let rec looks_random text i ~past =
  i + 1 < past
  && ((is_digit text.[i] && is_letter text.[i + 1]) || looks_random text (i + 1) ~past)
;;

let name_past text i ~stop =
  let first = if Char.equal text.[i] '$' then i + 1 else i in
  let is_variable_char c = is_alnum c || Char.equal c '_' in
  let past =
    if first >= stop then None
    else (
      match closing_of text.[first] with
      | None when first = i || not (is_variable_char text.[first]) -> None
      | None ->
        let past = skip text first ~stop is_variable_char in
        (* [$1] is an argument, [$2b] is no name. *)
        if is_digit text.[first] && past > first + 1 then None else Some past
      | Some closing ->
        let within i = min stop (i + longest_bracket) in
        let inner = skip text first ~stop:(within first) (Char.equal text.[first]) in
        let past =
          skip text inner ~stop (function
            | '-' | '.' | ' ' -> true
            | c -> is_variable_char c || is_other_script c)
        in
        if past > inner && past < stop && Char.equal text.[past] closing
        then Some (skip text past ~stop:(within past) (Char.equal closing))
        else None)
  in
  match past with
  | Some past when not (looks_random text i ~past) -> Some past
  | Some _ | None -> None
;;

let word_at text i ~stop =
  let rec read i ~holds_a_value =
    if i >= stop || is_blank text.[i] || past_written_blank text i ~stop > i
    then i, holds_a_value
    else (
      match name_past text i ~stop with
      | Some past -> read past ~holds_a_value
      | None ->
        read
          (if is_slash text.[i] then skip text i ~stop is_slash else i + 1)
          ~holds_a_value:(holds_a_value || is_alnum text.[i]))
  in
  read i ~holds_a_value:false
;;

(* Without the signs of the sentence around it, and without the letters of another script
   behind it, as those of a Korean particle. *)
let rec trimmed text ~first ~past =
  let is_around signs c = String.contains signs c || is_other_script c || is_slash c in
  if past > first
     && is_around ")]}>\"'`*.,;:!?" text.[past - 1]
     && not (starts_at text (past - String.length mask) mask)
  then trimmed text ~first ~past:(past - 1)
  else if first < past
          && is_around "([{<\"'`*" text.[first]
          && not (starts_at text first mask)
  then trimmed text ~first:(first + 1) ~past
  else first, past
;;

(* The words from [i] to [stop] with a letter or a digit of ASCII that is no part of a
   name, those next to each other as one. The first of them stays when it names a
   scheme. *)
let secret_words text i ~stop =
  let rec read i ~behind_one ~behind_a_scheme spans =
    if i >= stop then List.rev spans
    else (
      let behind = if is_blank text.[i] then i + 1 else past_written_blank text i ~stop in
      if behind > i
      then read behind ~behind_one ~behind_a_scheme spans
      else (
        let past, holds_a_value = word_at text i ~stop in
        let first, last = trimmed text ~first:i ~past in
        match spans with
        | _ when not holds_a_value ->
          let is_shown c = is_alnum c || is_other_script c in
          let holds_a_name = skip text i ~stop:past (fun c -> not (is_shown c)) < past in
          read past ~behind_one:(behind_one && not holds_a_name) ~behind_a_scheme spans
        | [] when (not behind_a_scheme) && names_scheme (String.sub text first (last - first)) ->
          read past ~behind_one ~behind_a_scheme:true spans
        | (from, _) :: earlier when behind_one ->
          read past ~behind_one ~behind_a_scheme ((from, last) :: earlier)
        | [] | _ :: _ -> read past ~behind_one:true ~behind_a_scheme ((first, last) :: spans)))
  in
  read i ~behind_one:false ~behind_a_scheme:false []
;;

(* Each value is read up to the next name, so that a text full of them takes no longer than
   another of its length. *)
let header_words text =
  let rec read seen ~open_quotes spans = function
    | [] -> List.concat (List.rev spans)
    | header :: later ->
      let open_quotes = quotes_open_at text seen ~stop:header.name open_quotes in
      let next =
        match later with
        | { name; _ } :: _ -> name
        | [] -> String.length text
      in
      let line_past = skip text header.value ~stop:next (fun c -> not (is_line_end c)) in
      let bare_past () =
        match open_quotes with
        | [] when follows_header_flag text header.name && not (is_blank text.[header.value - 1]) ->
          argument_past text header.value ~stop:line_past
        | [] | _ :: _ -> line_past
      in
      let past = value_past text header ~stop:line_past ~open_quotes ~bare_past in
      let stop = before_next_header text header.value ~stop:past in
      read header.name ~open_quotes (secret_words text header.value ~stop :: spans) later
  in
  read 0 ~open_quotes:[] [] (headers text)
;;

(* {1 Values behind a name} *)

(* [DB_PASSWORD=x], [password: x], ["password": "x"], [token => x] and [--password x]. The
   sign that closes the name can be one of printed JSON, as in [{\\"password\\":\\"x\\"}].
   Slack and Markdown can make the name stand out: [*password*: x], [**password:** x]. *)
let named_value =
  let open Re in
  let word = rep1 (alt [ rg 'a' 'z'; rg 'A' 'Z'; digit ]) in
  let name = group (seq [ word; rep (seq [ rep1 (set "_-"); word ]) ]) in
  let emphasis = set "*~_" in
  alt
    [ seq
        [ group (seq [ rep emphasis; name ])
        ; rep (set "*~_-")
        ; group (opt (seq [ rep (char '\\'); set "\"'`" ]))
        ; rep emphasis
        ; rep blank
        ; alt [ str "=>"; str ":="; char ':'; rep1 (char '=') ]
        ; alt [ seq [ emphasis; opt emphasis; rep1 blank ]; rep blank ]
        ]
    ; seq [ str "--"; group (seq [ rep (char '_'); name ]); rep (set "_-"); rep1 blank ]
    ]
  |> compile
;;

(* Each with the sign that closes its name, or none. A name goes with its quote signs, for
   what stands in front of them says what the value is in. *)
let named_values ~names_secret line =
  Re.all named_value line
  |> List.filter_map (fun found ->
    let whole, name, name_stop, sign =
      if Re.Group.test found 1
      then 1, 2, Re.Group.stop found 3, Re.Group.get found 3
      else 4, 5, Re.Group.stop found 5, ""
    in
    if not (names_secret (Re.Group.get found name))
    then None
    else (
      let first = Re.Group.start found whole in
      let opening = first - String.length sign in
      let name = if starts_at line opening sign then opening else first in
      Some ({ name; name_stop; value = Re.Group.stop found 0 }, sign)))
;;

(* No word with a letter stands in front of the one with the name, as in a file of settings
   or in [12: password: x]. *)
let is_first_word line name =
  let rec word i = if i > 0 && not (is_blank line.[i - 1]) then word (i - 1) else i in
  let start = word name in
  skip line 0 ~stop:start (fun c -> not (is_letter c || is_other_script c)) = start
;;

(* The end of a value with no quote sign. Where the line begins with its name, the value
   can hold blanks and is all of the rest. Elsewhere it is one word, and in a query it ends
   at the next [&]. An object or a list that is not JSON to a parser has no end that is
   known, so it takes the rest of the line. *)
let bare_value_past line { name; value; _ } ~takes_the_line =
  let stop = String.length line in
  let is_in_a_query =
    name > 0
    && (match line.[name - 1] with
        | '?' | '&' -> true
        | _ -> false)
  in
  let is_a_tree =
    value < stop
    && (match line.[value] with
        | '{' | '[' -> true
        | _ -> false)
    && Option.is_none (name_past line value ~stop)
  in
  if is_in_a_query
  then
    skip line value ~stop (function
      | '&' | '#' -> false
      | c -> not (is_blank c))
  else if takes_the_line || is_a_tree
  then stop
  else fst (word_at line value ~stop)
;;

(* Where a value stands, and whether a quote sign says where it ends. *)
type place =
  { first : int
  ; past : int
  ; closed : bool
  }

(* A value can hold the next name, as in [password: "my token: x"]. A word can also hold it
   with the start of its value, as in [{"token":null,"password":"x y"]. The word then goes
   on to the sign that closes that one. *)
let named_words ~names_secret line =
  let stop = String.length line in
  let rec read seen ~open_quotes places = function
    | [] -> List.rev places
    | (header, sign) :: later ->
      let quote = skip line header.value ~stop is_slash in
      let opens = quote < stop && is_quote line.[quote] in
      let closed = opens || (header.name > 0 && is_quote line.[header.name - 1]) in
      (match places with
       | last :: _
         when header.value < last.past && (last.closed || last.past = stop || not closed) ->
         read seen ~open_quotes places later
       | [] | _ :: _ ->
         let open_quotes = quotes_open_at line seen ~stop:header.name_stop open_quotes in
         let bare_past () =
           let takes_the_line =
             seen = 0 && String.equal sign "" && is_first_word line header.name
           in
           bare_value_past line header ~takes_the_line
         in
         let past =
           (* In a text that is cut in front it is not known which signs are open, so one in
              front of the value opens it. *)
           if opens
           then (
             let sign = String.sub line header.value (quote + 1 - header.value) in
             longest_quoted_past line (quote + 1) ~stop ~sign ~around:(around sign open_quotes))
           else value_past line header ~stop ~open_quotes ~bare_past
         in
         let places =
           match places with
           | last :: earlier when header.value < last.past ->
             { last with past = Int.max last.past past; closed } :: earlier
           | [] | _ :: _ -> { first = header.value; past; closed } :: places
         in
         read header.name_stop ~open_quotes places later)
  in
  read 0 ~open_quotes:[] [] (named_values ~names_secret line)
  |> List.concat_map (fun { first; past; closed = _ } -> secret_words line first ~stop:past)
;;

let redact_named ~names_secret text =
  String.split_on_char '\n' text
  |> List.map (fun line -> cover line (named_words ~names_secret line))
  |> String.concat "\n"
;;

(* {1 The whole} *)

(* [://bot:$TOKEN@] says where the password is, and holds none. *)
let names_a_password text (first, past) =
  match String.index_from_opt text (first + String.length "://") ':' with
  | Some colon when colon + 1 < past - 1 ->
    Option.equal Int.equal (name_past text (colon + 1) ~stop:(past - 1)) (Some (past - 1))
  | Some _ | None -> false
;;

(* [redact_structural_values] takes a key with no end to the end of the text, also where
   the line is only named. It does not see a line, or a URL, that is cut in two. *)
let mask_tokens text =
  let keys = List.map fst (offsets key_begin text) in
  let urls =
    offsets Secret_patterns.url_credential_re text
    |> List.filter (names_a_password text)
    |> List.map fst
  in
  let parts, from =
    List.fold_left
      (fun (parts, from) first -> String.sub text from (first + 1 - from) :: parts, first + 1)
      ([], 0)
      (List.sort Int.compare (keys @ urls))
  in
  String.sub text from (String.length text - from) :: parts
  |> List.rev_map Secret_patterns.redact_structural_values
  |> String.concat ""
;;

let redact text =
  if Secret_patterns.has_secret_token_shape text
     || Re.execp header_name (Secret_patterns.with_ascii_words text)
  then (
    let text = cover text (key_blocks text) in
    cover text (header_words text) |> mask_tokens)
  else text
;;
