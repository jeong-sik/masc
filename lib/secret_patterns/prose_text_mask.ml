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

let is_space = function
  | ' ' | '\t' -> true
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

(* Whether one of the characters from [i] to [stop] is. *)
let holds text i ~stop accepts = skip text i ~stop (fun c -> not (accepts c)) < stop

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

let past_written_line_end text i ~stop =
  past_written text i ~stop (function
    | 'n' | 'r' -> true
    | _ -> false)
;;

let is_behind_a_line_end text i = List.exists (starts_at text (i - 2)) [ "\\n"; "\\r" ]

let rec line_past text i ~stop =
  if i >= stop || is_line_end text.[i] || past_written_line_end text i ~stop > i
  then min i stop
  else line_past text (max (i + 1) (skip text i ~stop is_slash)) ~stop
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
let key_end_here = Re.compile (Re.seq [ Re.start; Secret_patterns.pem_header_or_footer "END " ])

let key_end_past text i =
  Re.exec_opt ~pos:i key_end_here text |> Option.map (fun found -> Re.Group.stop found 0)
;;

let is_key_sign = function
  | '+' | '/' | '=' -> true
  | _ -> false
;;

let is_key_char c = is_key_sign c || is_alnum c

(* No line of a key but the last is this short, and few commands are this long. *)
let key_line = 40

(* Between the first line of a key and its last one this is enough. *)
let key_part = 16

(* The number that an editor or a [grep -n] writes in front of a line. *)
let longest_line_number = 5

(* A random value soon has a letter behind a digit. A name hardly ever has. *)
let rec looks_random text i ~past =
  i + 1 < past
  && ((is_digit text.[i] && is_letter text.[i + 1]) || looks_random text (i + 1) ~past)
;;

(* A line of a key can start with a slash too. *)
let is_path text ~first ~past =
  let rec count i n =
    if i >= past then n else count (i + 1) (if Char.equal text.[i] '/' then n + 1 else n)
  in
  starts_at text first "/"
  && count first 0 >= 3
  && not (holds text first ~stop:past (Char.equal '+') || looks_random text first ~past)
;;

(* Behind what can stand between two lines of a key: line ends, also written ones, the signs of
   a quotation, a list or a program text, a run of [+], [/] and [=], and a line number. *)
let rec between_lines text i ~stop =
  if i >= stop then stop
  else (
    let written = past_written_blank text i ~stop in
    let run = skip text i ~stop is_key_char in
    let is_mark =
      run < stop
      && (not (holds text i ~stop:run (fun c -> not (is_key_sign c)))
          || (run - i <= longest_line_number
              && not (holds text i ~stop:run (fun c -> not (is_digit c)))))
    in
    match text.[i] with
    | _ when written > i -> between_lines text written ~stop
    | '\\' -> between_lines text (skip text i ~stop is_slash) ~stop
    | '-' when starts_at text i "-----" -> i
    | '>' | '|' | '#' | '*' | ',' | ';' | ':' | '(' | '-' -> between_lines text (i + 1) ~stop
    | c when is_blank c || is_quote c -> between_lines text (i + 1) ~stop
    | _ when run > i && is_mark -> between_lines text run ~stop
    | _ -> i)
;;

(* Behind the [DEK-Info: AES-256-CBC,00] in front of the lines too. *)
let rec notes_past text i ~stop =
  let i = between_lines text i ~stop in
  let colon = skip text i ~stop (fun c -> is_letter c || Char.equal c '-') in
  if i < colon && is_letter text.[i] && colon + 1 < stop && starts_at text colon ": "
  then notes_past text (skip text colon ~stop (fun c -> not (is_line_end c || is_slash c))) ~stop
  else i
;;

(* The end of the key behind the line that starts one. None when no key stands there. *)
let key_past text i ~stop =
  let rec lines_past i ~past =
    let run = skip text i ~stop is_key_char in
    if run - i >= key_part && not (is_path text ~first:i ~past:run)
    then lines_past (between_lines text run ~stop) ~past:(Some run)
    else i, past
  in
  (* The last lines can be short. *)
  let rec ends i ~short_lines =
    match key_end_past text i with
    | Some past -> Some past
    | None when i = String.length text -> Some i
    | None when short_lines = 0 -> None
    | None ->
      ends (between_lines text (skip text i ~stop is_key_char) ~stop) ~short_lines:(short_lines - 1)
  in
  match lines_past (notes_past text i ~stop) ~past:None with
  | _, None -> None
  | i, (Some _ as past) ->
    (match ends i ~short_lines:2 with
     | Some _ as past -> past
     | None -> past)
;;

(* From the line that starts a key to the one that ends it, or else to the end of its lines. No
   key goes on behind the line that starts the next one. *)
let key_blocks text =
  let add_block (first, from) (stop, blocks) =
    match key_past text from ~stop with
    | Some past -> first, (first, past) :: blocks
    | None -> first, blocks
  in
  List.fold_right add_block (offsets key_begin text) (String.length text, []) |> snd
;;

(* {1 What only names a value} *)

let is_variable_char c = is_alnum c || Char.equal c '_'

(* Whether a program writes a value at [i]. *)
let is_a_gap text i ~stop =
  List.exists (starts_at text i) [ "%s"; "%d"; "%v"; "%q"; "{}" ]
  && i + 2 <= stop
  && not (i + 2 < stop && is_alnum text.[i + 2])
;;

let closing_of = function
  | '<' -> Some '>'
  | '{' -> Some '}'
  | '[' -> Some ']'
  | '%' -> Some '%'
  | _ -> None
;;

(* [${{ a.b }}] has two of a kind. *)
let longest_bracket = 3

(* The end of the [$(..)] at [i]. None when it holds another one or a line end. *)
let substitution_past text i ~stop =
  let rec read i ~depth =
    if i >= stop || is_line_end text.[i] || starts_at text i "$(" then None
    else (
      let depth =
        match text.[i] with
        | '(' -> depth + 1
        | ')' -> depth - 1
        | _ -> depth
      in
      if depth = 0 then Some (i + 1) else read (i + 1) ~depth)
  in
  if starts_at text i "$(" then read (i + 1) ~depth:0 else None
;;

(* [$(echo x)] holds the value that it writes. *)
let writes_a_text =
  let writer = Re.(compile (seq [ bow; alt [ str "echo"; str "printf"; str "print" ]; eow ])) in
  fun text first past ->
    Re.execp writer (Secret_patterns.with_ascii_words (String.sub text first (past - first)))
;;

(* [K8S_TOKEN] *)
let is_constant text ~first ~past =
  let is_lower = function
    | 'a' .. 'z' -> true
    | _ -> false
  in
  holds text first ~stop:past (Char.equal '_') && not (holds text first ~stop:past is_lower)
;;

let name_past text i ~stop =
  let first = if Char.equal text.[i] '$' then i + 1 else i in
  let unless_random past = if looks_random text i ~past then None else Some past in
  let variable_past () =
    let past = skip text first ~stop is_variable_char in
    (* [$1] is an argument, [$2b] is no name. *)
    if past = first || (is_digit text.[first] && past > first + 1) then None
    else if is_constant text ~first ~past then Some past
    else unless_random past
  in
  let brackets_past closing =
    let within i = min stop (i + longest_bracket) in
    let inner = skip text first ~stop:(within first) (Char.equal text.[first]) in
    (* [${getToken()}], and [{os.environ["T"]}] in a Python text *)
    let is_code c = Char.equal closing '}' && String.contains "()[]?!+,\"'" c in
    let past =
      skip text inner ~stop (function
        | '-' | '.' | ' ' -> true
        | c -> is_variable_char c || is_other_script c || is_code c)
    in
    if past > inner && past < stop && Char.equal text.[past] closing
    then unless_random (skip text past ~stop:(within past) (Char.equal closing))
    else None
  in
  match substitution_past text i ~stop with
  | Some past -> if writes_a_text text i past then None else Some past
  | None when is_a_gap text i ~stop -> Some (i + 2)
  | None when first >= stop -> None
  | None ->
    (match closing_of text.[first] with
     | Some closing -> brackets_past closing
     | None -> if first > i then variable_past () else None)
;;

(* {1 Words} *)

let equals_at text i ~stop =
  let equals =
    skip text i ~stop (function
      | '_' | '.' | '-' -> true
      | c -> is_alnum c)
  in
  if equals > i && equals < stop && Char.equal text.[equals] '=' then Some equals else None
;;

(* [options.headers.Authorization], [authHeader], [string], [K8S_TOKEN]: letters as a person
   writes them in a program. *)
let is_identifier =
  let re =
    let open Re in
    let upper = rg 'A' 'Z' in
    let lower = rg 'a' 'z' in
    let longest_word = Some 15 in
    let constant_char = alt [ upper; rg '0' '9' ] in
    let constant =
      seq [ upper; rep constant_char; char '_'; rep (alt [ constant_char; char '_' ]) ]
    in
    let words =
      seq [ repn lower 0 longest_word; rep (seq [ upper; repn lower 1 longest_word ]) ]
    in
    let part = alt [ constant; words ] in
    let later = alt [ seq [ rep1 (set "._-"); part ]; seq [ char '.'; rep1 upper ] ] in
    compile (whole_string (seq [ rep (set "$_-"); part; rep later ]))
  in
  fun text ~first ~past -> past > first && Re.execp re (String.sub text first (past - first))
;;

(* [1.2.3], [^1.0], [>=2.1.0-beta.1] *)
let is_version =
  let re =
    let open Re in
    let number = rep1 (rg '0' '9') in
    let tag = seq [ char '-'; rep1 (rg 'a' 'z'); opt (seq [ char '.'; number ]) ] in
    compile
      (whole_string
         (seq [ rep (set "~^<>=v"); number; rep1 (seq [ char '.'; number ]); opt tag ]))
  in
  fun text ~first ~past -> Re.execp re (String.sub text first (past - first))
;;

let is_credential text ~first ~past =
  (not (is_identifier text ~first ~past))
  && (looks_random text first ~past
      || (past - first >= key_part && holds text first ~stop:past is_digit))
;;

type word =
  { word_past : int
  ; holds_a_value : bool
  ; names_a_value : bool
  }

let word_at text first ~stop =
  let equals = equals_at text first ~stop in
  let is_behind_equals i = Option.fold equals ~none:true ~some:(fun equals -> i > equals) in
  let rec read i ~holds_one ~names_one ~is_named =
    if i >= stop || is_blank text.[i] || past_written_blank text i ~stop > i
    then i, holds_one, names_one, is_named
    else (
      match name_past text i ~stop with
      | Some past ->
        read past ~holds_one ~names_one:true ~is_named:(is_named || Option.is_some equals)
      | None ->
        read
          (if is_slash text.[i] then skip text i ~stop is_slash else i + 1)
          ~holds_one:(holds_one || (is_alnum text.[i] && is_behind_equals i))
          ~names_one
          ~is_named)
  in
  let word_past, holds_one, names_a_value, is_named =
    read first ~holds_one:false ~names_one:false ~is_named:false
  in
  (* [name=] says that the value is what follows. *)
  let is_a_field =
    match equals with
    | None -> false
    | Some equals ->
      not (is_named || (equals + 1 = word_past && is_identifier text ~first ~past:equals))
  in
  if is_version text ~first ~past:word_past
  then { word_past; holds_a_value = false; names_a_value = false }
  else { word_past; holds_a_value = holds_one || is_a_field; names_a_value }
;;

let holds_a_value text ~first ~past = (word_at text first ~stop:past).holds_a_value

(* Without the signs of the sentence around it, and without the letters of another script
   behind it, as those of a Korean particle. *)
let rec trimmed text ~first ~past =
  let is_around signs c = String.contains signs c || is_other_script c || is_slash c in
  if past > first
     && is_around "()]}>\"'`*.,;:!?" text.[past - 1]
     && not (starts_at text (past - String.length mask) mask)
  then trimmed text ~first ~past:(past - 1)
  else if first < past
          && is_around "([{<\"'`*" text.[first]
          && not (starts_at text first mask)
  then trimmed text ~first:(first + 1) ~past
  else first, past
;;

let schemes =
  [ "bearer"; "basic"; "token"; "digest"; "oauth"; "oauth2"; "negotiate"; "bot"; "dpop"; "apikey"
  ; "key"; "splunk"; "aws4-hmac-sha256"; "vapid"
  ]
;;

let names_scheme word = List.exists (String.equal (String.lowercase_ascii word)) schemes

(* The words from [i] to [stop] that hold a value, those next to each other as one. The first
   stays when it names a scheme. *)
let secret_words text i ~stop =
  let is_shown c = is_alnum c || is_other_script c in
  let rec read i ~behind_one ~behind_a_scheme spans =
    if i >= stop then List.rev spans
    else (
      let behind = if is_blank text.[i] then i + 1 else past_written_blank text i ~stop in
      if behind > i
      then read behind ~behind_one ~behind_a_scheme spans
      else (
        let { word_past = past; holds_a_value; names_a_value } = word_at text i ~stop in
        let first, last = trimmed text ~first:i ~past in
        match spans with
        (* [Bearer $TOKEN] is all of the value. *)
        | [] when (not holds_a_value) && names_a_value && behind_a_scheme -> []
        | _ when not holds_a_value ->
          let behind_one = behind_one && not (holds text i ~stop:past is_shown) in
          read past ~behind_one ~behind_a_scheme spans
        | [] when (not behind_a_scheme) && names_scheme (String.sub text first (last - first)) ->
          read past ~behind_one ~behind_a_scheme:true spans
        | (from, _) :: earlier when behind_one ->
          read past ~behind_one ~behind_a_scheme ((from, last) :: earlier)
        | [] | _ :: _ -> read past ~behind_one:true ~behind_a_scheme ((first, last) :: spans)))
  in
  read i ~behind_one:false ~behind_a_scheme:false []
;;

(* {1 Headers} *)

type header =
  { name : int
  ; name_stop : int
  ; value : int
  ; is_closed : bool (* a quote sign ends the name, as in [{"Cookie": "a=b"}] *)
  }

let header_name =
  let open Re in
  (* A terminal reads [ESC\[31m] as a colour. *)
  let colour = seq [ str "\x1b["; rep (alt [ rg '0' '9'; char ';' ]); char 'm' ] in
  let quote_sign = seq [ rep (char '\\'); set "\"'`" ] in
  let blanks = rep (set " \t") in
  let written_blank = seq [ char '\\'; set "nrt" ] in
  compile
    (seq
       [ alt [ bow; written_blank; colour; str "-H" ]
       ; group (no_case (alt (List.map str Secret_patterns.sensitive_header_names)))
       ; group (seq [ opt (alt [ quote_sign; str "**"; colour ]); blanks; char ':'; blanks ])
       ])
;;

let headers text =
  Re.all header_name (Secret_patterns.with_ascii_words text)
  |> List.map (fun found ->
    let name_stop, value = Re.Group.offset found 2 in
    let is_closed = is_quote text.[name_stop] || is_slash text.[name_stop] in
    { name = Re.Group.start found 1; name_stop; value; is_closed })
;;

(* {2 Texts in quotes} *)

(* Where [sign], a quote sign with the slashes in front of it, closes the text that goes
   on at [i]. One more slash in front of it takes its meaning away. *)
let rec closing text i ~stop ~sign =
  let slashes = String.length sign - 1 in
  let quote = skip text i ~stop (fun c -> not (Char.equal c sign.[slashes])) in
  if quote >= stop then None
  else (
    let first = quote - slashes in
    if first >= i && slashes_before text quote = first
    then Some first
    else closing text (quote + 1) ~stop ~sign)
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
let rec quoted_past text i ~stop ~sign ~around =
  match closing text i ~stop ~sign with
  | None -> stop
  | Some closed ->
    let behind = closed + String.length sign in
    if (not (goes_on text behind ~stop))
       (* A program goes on with [.format(x)] or [%x]. *)
       || String.contains "`.%" text.[behind]
       || List.exists (Char.equal text.[behind]) around
    then closed
    else bare_past text behind ~stop ~around

and bare_past text i ~stop ~around =
  if not (goes_on text i ~stop) then min i stop
  else if is_quote text.[i]
  then quoted_past text (i + 1) ~stop ~sign:(String.make 1 text.[i]) ~around
  else (
    let slashes = skip text i ~stop is_slash - i in
    bare_past text (i + max 1 (slashes + (slashes mod 2))) ~stop ~around)
;;

(* The other signs that are open where [sign] is. One with a slash is not counted. *)
let around sign open_quotes =
  List.filter (fun other -> not (String.equal sign (String.make 1 other))) open_quotes
;;

(* The end of the value of a header behind a quote sign, in front of the one that closes it. *)
let past_opened_in_front text { name; value; _ } ~stop ~open_quotes =
  let sign_from = slashes_before text (name - 1) in
  let sign = String.sub text sign_from (name - sign_from) in
  quoted_past text value ~stop ~sign ~around:(around sign open_quotes)
;;

(* The end of a text that goes on at [i], in front of the first sign that closes one of the
   [open_quotes] around it. Each is looked for up to the one before. Else one that nothing
   closes is looked for in all the rest of a long line, and again at every name. *)
let past_open_quotes text i ~stop ~open_quotes =
  List.fold_left
    (fun stop sign ->
       let sign = String.make 1 sign in
       quoted_past text i ~stop ~sign ~around:(around sign open_quotes))
    stop
    open_quotes
;;

(* How a shell wants a single quote sign written in single quotes. *)
let nested_signs = [ {|'\''|}; {|'"'"'|} ]

(* In [ssh h 'curl -H '\''Cookie: a'\'' h'] the signs in front of the header close it too. *)
let past_nested_signs text { name; value; _ } ~stop =
  let rec find i signs =
    if i >= stop then None
    else if starts_at text i signs then Some i
    else find (i + 1) signs
  in
  let is_in_front signs = starts_at text (name - String.length signs) signs in
  Option.bind (List.find_opt is_in_front nested_signs) (find value)
;;

(* The quote signs that are open at [stop]. None is open at the start of a line. *)
let rec quotes_open_at text i ~stop open_quotes =
  if i >= stop then open_quotes
  else
    quotes_open_at text (i + 1) ~stop
      (match text.[i] with
       | c when is_line_end c -> []
       | sign when is_quote sign && not (starts_at text (i - 1) "\\") ->
         if List.exists (Char.equal sign) open_quotes
         then around (String.make 1 sign) open_quotes
         else sign :: open_quotes
       | _ -> open_quotes)
;;

(* {2 A value in a sentence} *)

(* The end of a word. [$(echo x)] is one. *)
let rec field_past text i ~stop =
  if i >= stop || is_blank text.[i] then i
  else (
    let past =
      match substitution_past text i ~stop with
      | Some past -> past
      | None -> Option.value (name_past text i ~stop) ~default:(i + 1)
    in
    field_past text past ~stop)
;;

(* [https://h.test/v1], [h.test/v1] and [/v1/a] *)
let is_an_address =
  let re =
    let open Re in
    let label = rep1 (alt [ rg 'a' 'z'; rg '0' '9'; char '-' ]) in
    let scheme = rep (alt [ rg 'a' 'z'; rg 'A' 'Z'; rg '0' '9' ]) in
    let host = seq [ label; rep1 (seq [ char '.'; label ]) ] in
    compile (seq [ bos; alt [ set "/~."; seq [ scheme; str "://" ]; seq [ host; char '/' ] ] ])
  in
  fun text ~first ~past -> Re.execp re (String.sub text first (past - first))
;;

(* An address in a sentence says where something is. *)
let is_a_credential_there text ~first ~past =
  is_credential text ~first ~past && not (is_an_address text ~first ~past)
;;

(* Whether the word that ends at [past] is a scheme, as those of [Hawk id="a"] and
   [KakaoAK 1a2b]: a value stands behind it. *)
let goes_on_with_a_value text past ~stop =
  let next = skip text past ~stop is_blank in
  let first, last = trimmed text ~first:next ~past:(field_past text next ~stop) in
  next > past
  && (Option.is_some (equals_at text next ~stop) || is_a_credential_there text ~first ~past:last)
;;

(* The place behind the next [;] or [,] that has a [name=value] behind it. *)
let rec next_field text i ~stop =
  let sign = skip text i ~stop (function ';' | ',' -> false | _ -> true) in
  if sign >= stop then None
  else (
    let name = skip text (sign + 1) ~stop is_space in
    if Option.is_some (equals_at text name ~stop) then Some name
    else next_field text (sign + 1) ~stop)
;;

let rec sentence_end text i ~stop =
  let sign = skip text i ~stop (function '.' | '?' | '!' -> false | _ -> true) in
  if sign + 1 >= stop then stop
  else if is_space text.[sign + 1] then sign
  else sentence_end text (sign + 1) ~stop
;;

(* The end of the fields behind [past] that stand in the same sentence. *)
let rec fields_past text past ~sentence ~stop =
  match next_field text (past - 1) ~stop:sentence with
  | Some field -> fields_past text (field_past text field ~stop) ~sentence ~stop
  | None -> past
;;

(* [Authorization: 401] *)
let longest_number = 4

(* The end of the credential that stands at [value], with a scheme in front of it and the
   [; name=value] of the same sentence behind it. The place itself when the words there are
   those of a sentence or of a program: [authorization: string]. *)
let sentence_past text value ~stop =
  let rec read i ~behind_a_scheme ~behind_words =
    let i = skip text i ~stop is_blank in
    if i >= stop then value
    else (
      let past = field_past text i ~stop in
      let first, last = trimmed text ~first:i ~past in
      let { holds_a_value; names_a_value; _ } = word_at text i ~stop:past in
      let is_a_number =
        (not behind_a_scheme)
        && last - first <= longest_number
        && not (holds text first ~stop:last (fun c -> not (is_digit c)))
      in
      let holds_a_value = holds_a_value && not is_a_number in
      let is_word () =
        (is_identifier text ~first ~past:last && not (goes_on_with_a_value text past ~stop))
        || (behind_words && not (is_a_credential_there text ~first ~past:last))
      in
      if not (holds_a_value || names_a_value)
      then
        read past ~behind_a_scheme ~behind_words:(behind_words || holds text i ~stop:past is_text)
      else if holds_a_value && names_scheme (String.sub text first (last - first))
      then read past ~behind_a_scheme:true ~behind_words
      else if holds_a_value && is_word ()
      then value
      else (
        let is_letters =
          not (holds text first ~stop:last (fun c -> not (is_letter c || Char.equal c '-')))
        in
        let past =
          if (not behind_a_scheme) && is_letters && goes_on_with_a_value text past ~stop
          then field_past text (skip text past ~stop is_blank) ~stop
          else past
        in
        fields_past text past ~sentence:(sentence_end text past ~stop) ~stop))
  in
  read value ~behind_a_scheme:false ~behind_words:false
;;

(* {2 The value of a header} *)

(* Up to two of these can stand in front of a quote sign in a program, as in [rb"x"]. Those of
   [it's] are none. *)
let sign_letters = "bBfFlLrRuU"

(* The quote sign that opens a text at [i], with its slashes: where it starts and ends. *)
let opening_sign text i ~stop =
  let first = skip text i ~stop:(min stop (i + 2)) (String.contains sign_letters) in
  let quote = skip text first ~stop is_slash in
  if quote < stop && is_quote text.[quote] then Some (first, quote + 1) else None
;;

(* The words of the next text in quotes, when it can be a value. *)
let next_text text i ~stop =
  let first = 1 + skip text i ~stop (fun c -> not (is_quote c)) in
  if first > stop then []
  else (
    let sign = String.sub text (first - 1) 1 in
    let past = Option.value (closing text first ~stop ~sign) ~default:stop in
    let is_a_sign = function
      | '=' | ':' -> true
      | c -> is_digit c
    in
    if holds text first ~stop:past is_a_sign
    then secret_words text first ~stop:past
    else [])
;;

(* The words of the text that the value is in, from [first] to [past]. One that says no value, as
   ['Basic ' + x] and [`Cookie:` `a=b`], leaves it to the next text of the line. *)
let text_words text first past ~line_past =
  match secret_words text first ~stop:past with
  | [] when past = first || is_blank text.[past - 1] ->
    next_text text (past + 1) ~stop:line_past
  | spans -> spans
;;

(* The words that the value of [header] is made of. Its line ends at [stop], and [open_quotes]
   are the signs that are open in front of it. *)
let value_words text ({ name; value; is_closed; _ } as header) ~stop ~open_quotes =
  let quoted_words (sign, first) ~around =
    let sign = String.sub text sign (first - sign) in
    text_words text first (quoted_past text first ~stop ~sign ~around) ~line_past:stop
  in
  let closes_a_text (sign, first) =
    first = sign + 1 && List.exists (Char.equal text.[sign]) open_quotes
  in
  match opening_sign text value ~stop with
  (* [{"Cookie": "a=b"}] *)
  | Some sign when is_closed -> quoted_words sign ~around:[]
  | None when is_closed ->
    let past = field_past text value ~stop in
    let first, last = trimmed text ~first:value ~past in
    if is_credential text ~first ~past:last
    then secret_words text value ~stop:past
    else []
  | Some _ | None when name > 0 && is_quote text.[name - 1] ->
    let past =
      match past_nested_signs text header ~stop with
      | Some past -> past
      | None -> past_opened_in_front text header ~stop ~open_quotes
    in
    text_words text value past ~line_past:stop
  (* [Authorization: f"Bearer {x}"] *)
  | Some sign when not (closes_a_text sign) -> quoted_words sign ~around:open_quotes
  | Some _ | None ->
    let stop = past_open_quotes text value ~stop ~open_quotes in
    let spans = secret_words text value ~stop:(sentence_past text value ~stop) in
    (* The first word of an API key header has no scheme. Even a word of just
       letters can be the entire key. Keep references, paths and status codes. *)
    let field = String.sub text name (header.name_stop - name) in
    if Secret_patterns.is_key_header_name field
    then (
      let first, last = trimmed text ~first:value ~past:(field_past text value ~stop) in
      if first = value && first < last
         && not (holds text first ~stop:last (fun c -> not (is_letter c)))
      then (
        match spans with
        | (start, _) :: _ when start = first -> spans
        | [] | _ :: _ -> (first, last) :: spans)
      else spans)
    else spans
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
      let stop = line_past text header.value ~stop:next in
      let words = value_words text header ~stop ~open_quotes in
      read header.name ~open_quotes (words :: spans) later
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

(* A name goes with its quote signs, for what stands in front of them says what the value is
   in. *)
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
      let is_closed = not (String.equal sign "") in
      Some { name; name_stop; value = Re.Group.stop found 0; is_closed }))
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
  else (word_at line value ~stop).word_past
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
    | header :: later ->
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
             seen = 0 && (not header.is_closed) && is_first_word line header.name
           in
           bare_value_past line header ~takes_the_line
         in
         let past =
           (* In a text that is cut in front it is not known which signs are open, so one in
              front of the value opens it. *)
           if opens
           then (
             let sign = String.sub line header.value (quote + 1 - header.value) in
             quoted_past line (quote + 1) ~stop ~sign ~around:(around sign open_quotes))
           else if closed
           then past_opened_in_front line header ~stop ~open_quotes
           else past_open_quotes line header.value ~stop:(bare_past ()) ~open_quotes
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

type bearer =
  { scheme : int
  ; token : int
  ; token_past : int
  }

let bearers text =
  Re.all Secret_patterns.bearer_token_re (Secret_patterns.with_ascii_words text)
  |> List.map (fun found ->
    { scheme = Re.Group.start found 0
    ; token = Re.Group.stop found 1
    ; token_past = Re.Group.stop found 0
    })
;;

let is_token text { scheme; token; token_past } =
  (match text.[scheme] with
   | 'A' .. 'Z' -> true
   | _ -> false)
  || (token_past - token >= key_part && not (holds text token ~stop:token_past (Char.equal '/')))
;;

(* [sk-prod] is a name that a person gave: words with no digit. A key has one, or more letters
   in a row than a word has. *)
let longest_word = 16

let is_made_of_words name =
  let is_short word = String.length word <= longest_word in
  (not (String.exists is_digit name))
  && String.split_on_char '-' name
     |> List.concat_map (String.split_on_char '_')
     |> List.for_all is_short
;;

let sk_names =
  let re =
    let open Re in
    let letter = alt [ rg 'a' 'z'; rg 'A' 'Z'; rg '0' '9'; set "_-" ] in
    compile (seq [ bow; str "sk-"; rep1 letter ])
  in
  fun text ->
    offsets re (Secret_patterns.with_ascii_words text)
    |> List.filter (fun (first, past) -> is_made_of_words (String.sub text first (past - first)))
    |> List.map fst
;;

(* [redact_structural_values] takes a key with no end to the end of the text, also where the
   line is only named, any word with a digit behind [bearer], and any word that starts with
   [sk-]. It does not see a line, a URL, a name or a token that is cut in two. *)
let mask_tokens text =
  let cut_behind first = first + 1, first + 1 in
  let keys = List.map (fun (first, _) -> cut_behind first) (offsets key_begin text) in
  let urls =
    offsets Secret_patterns.url_credential_re text
    |> List.filter (names_a_password text)
    |> List.map (fun (first, _) -> cut_behind first)
  in
  let names = List.map cut_behind (sk_names text) in
  let tokens =
    List.map
      (fun bearer ->
         bearer.token, if is_token text bearer then bearer.token_past else bearer.token)
      (bearers text)
  in
  let add_part (parts, from) (first, past) =
    if first < from then parts, from
    else (
      let parts = String.sub text from (first - from) :: parts in
      if past > first then mask :: parts, past else parts, first)
  in
  let by_place (first, _) (other, _) = Int.compare first other in
  let parts, from =
    List.fold_left add_part ([], 0) (List.stable_sort by_place (keys @ urls @ names @ tokens))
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
