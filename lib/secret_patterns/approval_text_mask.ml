module Prose = Prose_text_mask

let starts_at = Prose.starts_at
let cover = Prose.cover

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
   a quote, start a shell expansion, or divide one value from the next. *)
let is_value_char = function
  | ' ' | '\t' | '\n' | '\r' | ';' | '&' | '|' | '<' | '>' | '(' | ')' | '`' | '"' | '\'' | '\\'
  | ',' | '$' | '{' -> false
  | _ -> true
;;

let skip text i accepts = Prose.skip text i ~stop:(String.length text) accepts

(* {1 Header values} *)

type opening =
  | Quoted of string (* right behind these quote signs of an argument *)
  | Line (* at the start of one *)
  | Bare
  | Inside_word

(* A header starts a word. In [A=Cookie: x] it is the value of [A], in
   [> Cookie: x] the name of a file, and [x] is the program that runs. A quote sign
   right before the name opens a text when it is one of [open_quotes] there. *)
let opening text i ~open_quotes =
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
  let quoted i =
    if i > 0
       &&
       match text.[i - 1] with
       | ('"' | '\'') as sign ->
         starts_at text (i - 2) "\\" || List.exists (Char.equal sign) open_quotes
       | _ -> false
    then (
      let first = Prose.slashes_before text (i - 1) in
      Some (Quoted (String.sub text first (i - first))))
    else None
  in
  let word i = if after_space i then Bare else Inside_word in
  match quoted i with
  | Some quoted -> quoted
  | None when i = 0 -> Line
  | None ->
    (match text.[i - 1] with
     | '\n' | '\r' when after_space i -> Line
     | '=' ->
       (* [--header=Cookie: x] is one argument. *)
       let rec back j =
         if j > 0 && i - j < 64 && is_name_char text.[j - 1] then back (j - 1) else j
       in
       let flag = back (i - 1) in
       if not (starts_at text flag "-") then Inside_word
       else Option.value (quoted flag) ~default:(word flag)
     | _ -> word i)
;;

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

(* Stops before [$] and [{], for a shell expands them into more words, sets a
   variable, or runs a command ([x$IFS/tmp/run], [x${IFS:0:1}/tmp/run],
   [x{-o,/tmp/pwn}]). A run that only names values is none. *)
let value_at text i ~stop =
  let first = quote_signs text i in
  let past = Prose.skip text first ~stop is_value_char in
  let signs = String.sub text i (first - i) in
  if past > first && starts_at text past signs && snd (Prose.word_at text first ~stop:past)
  then Some { first; past; behind = past + String.length signs }
  else None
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
    Prose.names_scheme (String.sub text from (word - from))
    || Option.is_some (equals_at text next)
    || ends_header text ~name (skip text next is_value_char)
  in
  if word > from
     && next > word
     && next < String.length text
     && (is_value_char text.[next]
         || quote_signs text next > next
         || Char.equal text.[next] '$'
         || Char.equal text.[next] '{')
     && is_scheme ()
  then next
  else from
;;

let names_a_file text i =
  List.exists (starts_at text i) [ "/"; "./"; "../"; "~/" ]
;;

let divides_fields = function
  | ';' | ',' | '&' | '|' -> true
  | _ -> false
;;

let field_value text { first; past; behind = _ } spans =
  if names_a_file text first then spans else (first, past) :: spans
;;

(* The value of each [name=value] that stands at [i] or right behind a sign that divides
   two of them: the other cookies, and the fields of a signed request. All else stays,
   for it can be what runs, and what that is given:
   [bash -c 'Cookie: x; ./deploy --to=h']. A value in quotes that is more than one run
   stays too, and a field behind a sign in it does not. *)
let rec fields text i ~stop spans =
  if i >= stop then spans
  else (
    let behind, spans =
      match equals_at text i with
      | Some equals when equals < stop ->
        (match value_at text (equals + 1) ~stop with
         | Some value -> value.behind, field_value text value spans
         | None -> equals + 1, spans)
      | Some _ | None -> i, spans
    in
    let sign = Prose.skip text behind ~stop (fun c -> not (divides_fields c)) in
    let next = Prose.skip text sign ~stop (fun c -> divides_fields c || is_space c) in
    fields text next ~stop spans)
;;

(* [, name=value] behind a value with no quote around it. A [;] ends the command there, and
   what is behind it is the next one. *)
let rec bare_fields text i ~stop spans =
  let sign = skip text i is_space in
  let name = skip text (sign + 1) is_space in
  match equals_at text name with
  | Some equals when starts_at text sign "," && equals < stop ->
    (match value_at text (equals + 1) ~stop with
     | Some value -> bare_fields text value.behind ~stop (field_value text value spans)
     | None -> spans)
  | Some _ | None -> spans
;;

(* Where the value of a header stands. *)
type place =
  | In_quotes of
      { from : int
      ; sign : string (* what opened them *)
      ; around : char list (* the signs of the texts they are in *)
      }
  | On_a_line
  | In_a_word

(* None when what is behind the name may be no value: in [sudo -p Cookie: run] it is what
   runs. [reading] is the text as a shell reads it. *)
let place text reading { Prose.name; name_stop = _; value } ~open_quotes =
  let in_own_quotes () =
    let from = quote_signs text value in
    if from > value
    then (
      let sign = String.sub text value (from - value) in
      Some (In_quotes { from; sign; around = open_quotes }))
    else None
  in
  match opening text name ~open_quotes with
  | Quoted sign ->
    Some (In_quotes { from = value; sign; around = Prose.around sign open_quotes })
  | Line -> Some On_a_line
  | Bare ->
    if (not (is_space text.[value - 1])) || Command_secret_mask.starts_a_text reading name
    then Some (Option.value (in_own_quotes ()) ~default:In_a_word)
    else None
  | Inside_word ->
    (* [fetch(u,{headers:{Authorization:'Bearer x'}})] *)
    if Command_secret_mask.starts_a_text reading name then in_own_quotes () else None
;;

(* In printed JSON, and for [printf], a line end is written [\\n]. *)
let rec line_stop text i ~stop =
  if i >= stop || is_line_end text.[i] || Prose.past_written_line_ends text i ~stop > i
  then min i stop
  else line_stop text (max (i + 1) (Prose.skip text i ~stop (Char.equal '\\'))) ~stop
;;

(* [next] is where the next header stands. *)
let header_value text { Prose.name; name_stop = _; value } place ~next spans =
  let from, stop =
    match place with
    | In_quotes { from; sign; around } ->
      let stop = line_stop text from ~stop:next in
      from, Prose.shortest_quoted_past text from ~stop ~sign ~around
    | On_a_line -> value, line_stop text value ~stop:next
    | In_a_word -> value, next
  in
  (* ["Basic x"] *)
  let from = if Option.is_none (value_at text from ~stop) then quote_signs text from else from in
  let start = credential text ~name from in
  let credential =
    match equals_at text start with
    | Some equals when quote_signs text (equals + 1) > equals + 1 -> None
    | Some _ | None -> value_at text start ~stop
  in
  let behind, spans =
    match credential with
    | Some { first; past; behind } -> behind, (first, past) :: spans
    | None -> start, spans
  in
  match place, credential with
  | (In_quotes _ | On_a_line), (Some _ | None) -> fields text behind ~stop spans
  | In_a_word, Some _ -> bare_fields text behind ~stop spans
  | In_a_word, None -> spans
;;

(* Each value is read up to the next header, so that a text full of them takes no longer
   than another of its length. *)
let header_values text =
  let rec quotes_open_at i ~stop open_quotes =
    if i >= stop then open_quotes
    else
      quotes_open_at (i + 1) ~stop
        (match text.[i] with
         | ('"' | '\'') as sign when not (starts_at text (i - 1) "\\") ->
           if List.exists (Char.equal sign) open_quotes
           then List.filter (fun other -> not (Char.equal sign other)) open_quotes
           else sign :: open_quotes
         | _ -> open_quotes)
  in
  let rec values spans = function
    | [] -> List.rev spans
    | (header, place) :: later ->
      let next =
        match later with
        | ({ Prose.name; _ }, _) :: _ -> name
        | [] -> String.length text
      in
      values (header_value text header place ~next spans) later
  in
  match Prose.headers text with
  | [] -> []
  | headers ->
    let reading = Command_secret_mask.read_quotes text in
    let _, _, placed =
      List.fold_left
        (fun (seen, open_quotes, placed) header ->
           let name = header.Prose.name in
           let open_quotes = quotes_open_at seen ~stop:name open_quotes in
           let placed =
             match place text reading header ~open_quotes with
             | Some place -> (header, place) :: placed
             | None -> placed
           in
           name, open_quotes, placed)
        (0, [], [])
        headers
    in
    values [] (List.rev placed)
;;

(* Only short options without an argument can precede [-H] in the same word.
   In [-oH...] the H belongs to the output path. See [curl --help all]. *)
let curl_switch = String.contains "012346:#afgijklnpqsvBGIJLMNORSVZ"

let after_curl_header_flag argument flag =
  match List.find_opt (starts_at argument flag) [ "--header="; "--proxy-header=" ] with
  | Some sign -> flag + String.length sign
  | None when starts_at argument flag "-" ->
    let next = skip argument (flag + 1) curl_switch in
    if starts_at argument next "H" then next + 1 else flag
  | None -> flag
;;

(* Whether an argument of [curl] is a header from its start. In
   [https://cookie:x1@h/up] the name is a user, and what is behind it says where [curl]
   sends the rest. *)
let is_a_header argument =
  let flag = quote_signs argument 0 in
  let value = quote_signs argument (after_curl_header_flag argument flag) in
  match Prose.headers argument with
  | { Prose.name; name_stop = _; value = _ } :: _ -> name = skip argument value is_space
  | [] -> false
;;

(* What [curl] is given it sends, and nothing runs it. So a header there is masked as one
   in a text that is only read. *)
let sent_header_words text =
  match Prose.headers text with
  | [] -> []
  | _ :: _ ->
    Command_secret_mask.sent_arguments text
    |> List.concat_map (fun (first, past) ->
      let argument = String.sub text first (past - first) in
      if is_a_header argument
      then
        Prose.header_words argument
        |> List.map (fun (from, stop) -> first + from, first + stop)
      else [])
;;

(* {1 A bearer token with no header name} *)

type bearer =
  { scheme : int
  ; token : int
  }

(* Each [Bearer x1], on the reading of [redact_text]. A token holds a digit, so
   [Bearer token] in a sentence stays. *)
let bearers text =
  List.map
    (fun found -> { scheme = Re.Group.start found 0; token = Re.Group.stop found 1 })
    (Re.all Secret_patterns.bearer_token_re (Secret_patterns.with_ascii_words text))
;;

(* Where the token of [AUTH="Bearer x1"] and [send.py Bearer x1] starts. In
   [A=bearer run1], [A=""bearer run1] and [sudo -p bearer run1] the second word is what
   runs. *)
let bearer_tokens text =
  match bearers text with
  | [] -> []
  | bearers ->
    let reading = Command_secret_mask.read_quotes text in
    List.filter_map
      (fun { scheme; token } ->
         if Command_secret_mask.starts_a_text reading scheme then Some token else None)
      bearers
;;

(* {1 Keys and URLs} *)

let is_base64_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '+' | '/' | '=' -> true
  | _ -> false
;;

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
    if past - first >= Prose.key_line then lines past ~behind_a_line:true
    else behind_a_line && footer_at (skip_breaks past)
  in
  lines from ~behind_a_line:false
;;

let key_line_re =
  let open Re in
  compile (repn (alt [ rg 'a' 'z'; rg 'A' 'Z'; rg '0' '9'; set "+/=" ]) Prose.key_line None)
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
    List.map (fun (_, past) -> past, true) (Prose.offsets Prose.key_begin text)
    @ List.map (fun (first, _) -> first, false) (Prose.offsets Prose.key_end text)
    |> List.sort compare
  in
  let rec cross borders ~in_block first =
    match borders with
    | (border, opens) :: rest when border <= first -> cross rest ~in_block:opens first
    | _ -> borders, in_block
  in
  let _, _, lines =
    List.fold_left
      (fun (borders, in_block, lines) (first, past) ->
         let borders, in_block = cross borders ~in_block first in
         let first = behind_escape text first in
         let is_line =
           in_block && past - first >= Prose.key_line && not (Prose.is_path text ~first ~past)
         in
         borders, in_block, if is_line then (first, past) :: lines else lines)
      (borders, false, [])
      (Prose.offsets key_line_re text)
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

(* Where [redact_text] would mask on into the command: it takes a header to the
   end of its line, a key block with no end to the end of the text, [$(..)] as
   part of a password, and in [A=bearer run1] the program that runs. It does not
   see a name cut at one of these. *)
let seams text =
  let bearers = List.map (fun { token; scheme = _ } -> token) (bearers text) in
  let headers = List.map (fun header -> header.Prose.name_stop) (Prose.headers text) in
  let keys =
    List.filter_map
      (fun (first, past) -> if is_whole_key text ~from:past then None else Some (first + 1))
      (Prose.offsets Prose.key_begin text)
  in
  let urls =
    List.filter_map
      (fun (first, past) ->
         if holds_a_command (String.sub text first (past - first)) then Some (first + 1) else None)
      (Prose.offsets Secret_patterns.url_credential_re text)
  in
  List.sort_uniq Int.compare (bearers @ headers @ keys @ urls)
;;

module Positions = Set.Make (Int)

(* The quotes are read in [text] as it is: a mask can take the [#] or the quote
   sign that tells what is quoted. The token goes after [redact_text] has seen it
   whole, for a known secret can go on where a token ends. *)
let redact ~redact_text text =
  let text = cover text (sent_header_words text) in
  let tokens = Positions.of_list (bearer_tokens text) in
  let cuts = Positions.elements (Positions.union tokens (Positions.of_list (seams text))) in
  let part from past =
    let shown = redact_text (String.sub text from (past - from)) in
    if Positions.mem from tokens
    then (
      let past = skip shown 0 is_value_char in
      if past > 0 then cover shown [ 0, past ] else shown)
    else shown
  in
  let reversed, last =
    List.fold_left (fun (parts, from) cut -> part from cut :: parts, cut) ([], 0) cuts
  in
  let rest = part last (String.length text) in
  let text = String.concat "" (List.rev (rest :: reversed)) in
  let text = cover text (Prose.offsets plain_url_credential_re text) in
  let text = cover text (key_lines text) in
  cover text (header_values text)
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
