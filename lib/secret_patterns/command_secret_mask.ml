let mask = "[REDACTED]"

let is_name_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' -> true
  | _ -> false
;;

let is_space = function
  | ' ' | '\t' -> true
  | _ -> false
;;

let is_line_end = function
  | '\n' | '\r' -> true
  | _ -> false
;;

let is_shell_sign = function
  | ';' | '&' | '|' | '<' | '>' | '(' | ')' | '`' -> true
  | _ -> false
;;

let is_quote_sign = function
  | '"' | '\'' | '\\' -> true
  | _ -> false
;;

let starts_at text i prefix =
  let len = String.length prefix in
  i >= 0 && i + len <= String.length text && String.equal (String.sub text i len) prefix
;;

(* A longer name is read from its last characters, so that a long run of name
   characters is not read again for each of them. *)
let longest_name = 64

(* Key names recognized by {!Secret_key_name} that are not in
   {!Secret_patterns.sensitive_field_names} because logs mask fewer keys. *)
let extra_secret_key_names = [ "signing_key"; "encryption_key" ]

let is_secret_name =
  (* The longest known name has four words. *)
  let last_words words =
    let count = List.length words in
    List.filteri (fun i _ -> i >= count - 4) words
  in
  let rec any_tail = function
    | [] -> false
    | _ :: rest as words ->
      let joined = String.concat "_" words in
      Secret_patterns.is_sensitive_key joined
      || List.exists (String.equal joined) extra_secret_key_names
      || any_tail rest
  in
  fun name ->
    (* [db-password] is a password and [github_token] a token: the name is read
       from its end. [password-file] and [token-count] end in another word. *)
    String.lowercase_ascii name
    |> String.map (function '-' -> '_' | c -> c)
    |> String.split_on_char '_'
    |> List.filter (fun word -> not (String.equal word ""))
    |> last_words
    |> any_tail
;;

let is_assigned_a_secret name =
  let assigned = String.lowercase_ascii name ^ "=" in
  is_secret_name name
  || List.exists
       (fun suffix -> String.ends_with ~suffix assigned)
       Secret_patterns.sensitive_cli_assignment_markers
;;

(* These say that there is no value, that it is asked for, or that it is shown:
   the next word is something else. *)
let flags_without_value = [ "--no-"; "--ask-"; "--show-" ]

let is_secret_flag flag =
  String.starts_with ~prefix:"--" flag
  && String.length flag <= longest_name
  && (not (List.exists (fun prefix -> String.starts_with ~prefix flag) flags_without_value))
  && (List.exists (String.equal (String.lowercase_ascii flag)) Secret_patterns.sensitive_cli_flags
      || is_secret_name flag)
;;

let rec name_start text ~first i =
  if i > first && is_name_char text.[i - 1] then name_start text ~first (i - 1) else i
;;

let rec name_end text i =
  if i < String.length text && is_name_char text.[i] then name_end text (i + 1) else i
;;

(* What stands before an assignment. The [/] of [sed 's/password=.*/x/'] is not
   here: what follows is a rule for a file, and the reader has to see it. *)
type before =
  | Word_start
  | Divider of char
  | Other

(* [--env=API_TOKEN=x]: the [=] at [i] ends the name of a flag. *)
let follows_flag text i =
  starts_at text (name_start text ~first:(max 0 (i - longest_name)) i) "-"
;;

let before_name text start =
  if start = 0 then Word_start
  else (
    match text.[start - 1] with
    | ' ' | '\t' | '\n' | '\r' | '"' | '\'' | '.' | '{' | '[' -> Word_start
    | c when is_shell_sign c -> Word_start
    | '=' when follows_flag text (start - 1) -> Word_start
    | (',' | '?' | ':') as c -> Divider c
    | _ -> Other)
;;

type found =
  { from : int
  ; divider : char option (* the value ends at the next one *)
  }

let assignment text i =
  let start = name_start text ~first:(max 0 (i - longest_name)) i in
  let name = String.sub text start (i - start) in
  let is_secret =
    (not (String.equal name ""))
    && (not (starts_at text (i + 1) "="))
    (* The value of an alias is a command. *)
    && (not (starts_at text (start - 6) "alias." || starts_at text (start - 6) "alias "))
    && is_assigned_a_secret name
  in
  let found divider = Some { from = i + 1; divider } in
  if not is_secret then None
  else (
    match before_name text start with
    | Word_start -> found None
    | Divider c -> found (Some c)
    | Other -> None)
;;

(* A line end closes the command, and the next word is a program that runs. Only
   a [\] right before it carries the command on, and not in a comment. *)
let after_separators text ~from =
  let has_comment_sign i =
    let rec loop i =
      i >= 0 && (not (is_line_end text.[i])) && (Char.equal text.[i] '#' || loop (i - 1))
    in
    loop (i - 1)
  in
  let rec loop i ~spaced =
    if i < String.length text && is_space text.[i] then loop (i + 1) ~spaced:true
    else if starts_at text i "\\\n" && not (has_comment_sign i) then loop (i + 2) ~spaced
    else i, spaced
  in
  loop from ~spaced:false
;;

(* A flag starts a word. In [A=--password x] and [A="b "--password x] it is part
   of the value of [A], in [> --password x] and [<<- --password x] it names a
   file or the end of a text, and [x] is the program that runs. Behind a quote
   sign it starts one only when the sign does and is the first of the text: a
   later one may close a quote, and what opens it is not read here. *)
let rec opens_word text ~first_quote i =
  let rec before_spaces i ~spaced =
    if i > 0 && is_space text.[i - 1] then before_spaces (i - 1) ~spaced:true
    else if starts_at text (i - 2) "\\\n" then before_spaces (i - 2) ~spaced
    else i, spaced
  in
  let word, spaced = before_spaces i ~spaced:false in
  word = 0
  ||
  match text.[word - 1] with
  | '\n' -> true
  | '\\' | '<' | '>' -> false
  | '-' when starts_at text (word - 3) "<<-" -> false
  | '|' | '&' -> spaced && not (starts_at text (word - 2) ">" || starts_at text (word - 2) "<")
  | '"' | '\'' when not spaced ->
    word - 1 = first_quote && opens_word text ~first_quote first_quote
  | _ -> spaced
;;

(* Where a value may start, when the name before it is read at [i]. A word that
   starts with [-] after a flag is the next flag. *)
let value_at text ~first_quote i =
  match text.[i] with
  | '=' -> assignment text i
  | '-' when opens_word text ~first_quote i ->
    let stop = name_end text i in
    let from, spaced = after_separators text ~from:stop in
    if spaced
       && from < String.length text
       && (not (Char.equal text.[from] '-'))
       && is_secret_flag (String.sub text i (stop - i))
    then Some { from; divider = None }
    else None
  | _ -> None
;;

(* A [\\] counts as one only in front of a quote sign. *)
let rec skip_quote_signs text i =
  let rec skip_slashes i = if starts_at text i "\\" then skip_slashes (i + 1) else i in
  let sign = skip_slashes i in
  if starts_at text sign "\"" || starts_at text sign "'" then skip_quote_signs text (sign + 1) else i
;;

(* The program or file the command uses is for the reader to judge. *)
let names_a_file text i =
  let i = skip_quote_signs text i in
  List.exists (starts_at text i) [ "/"; "./"; "../"; "~/" ]
;;

let rec word_end text ~divider i =
  if i >= String.length text then i
  else (
    let c = text.[i] in
    if is_space c || is_line_end c || is_shell_sign c || Option.equal Char.equal divider (Some c)
    then i
    else word_end text ~divider (i + 1))
;;

(* [password=.*] in a search, [--secret id=key,src=/path], which says where a
   secret is, and [$NAME], which names one. A [$] can also put a program in the
   word, as in [TOKEN=x$IFS/tmp/run]. *)
let is_more_than_a_value = function
  | '*' | ',' | '\\' | '$' -> true
  | _ -> false
;;

(* A value of more than one part, as ['v1'abc], [v1"abc"] and ["it's"]: where it ends
   when each quote that opens in it closes in it. The quote signs from [last] to [stop]
   can be those of a text around the value. *)
let joined_end text ~from ~last ~stop =
  let rec loop i ~opened ~past =
    let past = if i >= last && Option.is_none opened then Some i else past in
    if i >= stop
    then past
    else (
      let opened =
        match opened, text.[i] with
        | None, (('"' | '\'') as sign) -> Some sign
        | Some sign, c when Char.equal sign c -> None
        | (None | Some _), _ -> opened
      in
      loop (i + 1) ~opened ~past)
  in
  loop from ~opened:None ~past:None
;;

(* The part of the word from [from] to [stop] that a mask covers, if one does.
   The word holds no space and no shell sign. A quote that opens in it and does
   not close says that the value goes on behind one, and a [\] at the end says
   the same: such a value is shown. A text that is [cut] off ends before the quote
   does, and no shell runs it. *)
let covered text ~cut ~from ~stop =
  let is_cut = cut && stop = String.length text in
  let rec back i = if i > from && is_quote_sign text.[i - 1] then back (i - 1) else i in
  let first = skip_quote_signs text from in
  let last = back stop in
  if first >= last then None
  else (
    let core = String.sub text first (last - first) in
    let count sign =
      String.fold_left (fun n c -> if Char.equal c sign then n + 1 else n) 0 core
    in
    let opening = String.sub text from (first - from) in
    let closing = String.sub text last (stop - last) in
    let closes sign = (not (String.contains opening sign)) || String.contains closing sign in
    let goes_on =
      (stop < String.length text
       && Char.equal text.[stop - 1] '\\'
       && not (Char.equal text.[stop] '\n'))
      (* A call, as in [secret=os.system('id')]. *)
      || (stop < String.length text && Char.equal text.[stop] '(')
    in
    let is_whole =
      closes '"' && closes '\'' && count '"' mod 2 = 0 && count '\'' mod 2 = 0
    in
    if goes_on || String.exists is_more_than_a_value core
    then None
    else if is_whole || is_cut
    then Some (first, last)
    else Option.map (fun past -> from, past) (joined_end text ~from ~last ~stop))
;;

(* What to show for the value from [first] to [last]. The name of a header stays in
   view: [redact_text] masks what is behind it, also in the next argument, and
   finds nothing to mask without the name. *)
let masked text ~first ~last =
  let rec skip_spaces i =
    if i < String.length text && is_space text.[i] then skip_spaces (i + 1) else i
  in
  let behind = skip_spaces last in
  let past = if starts_at text behind ":" then behind + 1 else last in
  match Secret_patterns.find_header_name (String.sub text first (past - first)) with
  | None -> mask
  | Some (name, value) ->
    let name = first + name in
    let value = min last (first + value) in
    String.concat
      ""
      [ (if name > first then mask else "")
      ; String.sub text name (value - name)
      ; (if value = last
         then ""
         else if starts_at text value mask
         then String.sub text value (last - value)
         else mask)
      ]
;;

(* {1 The quotes of a command} *)

let rec back_while text accepts i =
  if i > 0 && accepts text.[i - 1] then back_while text accepts (i - 1) else i
;;

let rec skip_while text accepts i =
  if i < String.length text && accepts text.[i] then skip_while text accepts (i + 1) else i
;;

(* A [\] in front of the character at [i] takes its meaning away. *)
let is_escaped text i = (i - back_while text (Char.equal '\\') i) mod 2 = 1

let is_word_char c = not (is_space c || is_line_end c || is_shell_sign c)

let ends_a_redirect text past =
  past > 0
  &&
  match text.[past - 1] with
  | '<' | '>' -> true
  | '-' -> starts_at text (past - 3) "<<-"
  | '|' | '&' -> starts_at text (past - 2) ">" || starts_at text (past - 2) "<"
  | _ -> false
;;

(* What a command can stand behind, when it is the first word of one itself. *)
let opens_a_command word = List.exists (String.equal word) [ "then"; "do"; "else"; "{" ]

type quote =
  | Double
  | Single
  | Escaping (* [$'x'] *)

(* What makes a shell take a text as one. *)
type opener =
  | Quote of quote
  | Here of { expands : bool } (* a [<<'E'], or a [<<E], which replaces names in the text *)

(* All characters of one text have the same of these. *)
type quoted =
  { first : int
  ; opener : opener
  ; mutable past : int (* its end, as far as it is read *)
  }

(* What a [<<] says of the text behind its line. *)
type here_text =
  { ending : string (* the line that ends it *)
  ; strips_tabs : bool (* tabs in front of that line do not count *)
  ; expands : bool
  }

(* The [<<] at [i], and the end of its word. None when that is not known. *)
let here_text_at text i =
  let strips_tabs = starts_at text (i + 2) "-" in
  let word = skip_while text is_space (if strips_tabs then i + 3 else i + 2) in
  let read first ~accepts ~closing ~expands =
    let last = skip_while text accepts first in
    let past = last + String.length closing in
    if last > first
       && starts_at text last closing
       && not (past < String.length text && is_word_char text.[past])
    then Some ({ ending = String.sub text first (last - first); strips_tabs; expands }, past)
    else None
  in
  let is_plain = function
    | '"' | '\'' | '\\' | '$' | '`' | '\n' -> false
    | _ -> true
  in
  if starts_at text word "\""
  then read (word + 1) ~accepts:is_plain ~closing:"\"" ~expands:false
  else if starts_at text word "'"
  then read (word + 1) ~accepts:is_plain ~closing:"'" ~expands:false
  else if starts_at text word "\\"
  then read (word + 1) ~accepts:is_name_char ~closing:"" ~expands:false
  else read word ~accepts:is_name_char ~closing:"" ~expands:true
;;

(* The end of the text from [start], and the end of the line that ends it. A line goes on
   behind a [\]. *)
let here_text_past text start { ending; strips_tabs; expands } =
  let rec read i ~goes_on =
    let line_past = skip_while text (fun c -> not (Char.equal c '\n')) i in
    let first = if strips_tabs then skip_while text (Char.equal '\t') i else i in
    if (not goes_on) && line_past - first = String.length ending && starts_at text first ending
    then Some (max start (i - 1), line_past)
    else if line_past = String.length text
    then None
    else read (line_past + 1) ~goes_on:(expands && is_escaped text line_past)
  in
  read start ~goes_on:false
;;

(* The end of the [${..}] at [i]. None when a sign in it can end it earlier or later. *)
let braces_past text i =
  let opens_another i =
    i < String.length text
    &&
    match text.[i] with
    | '(' | '{' | '[' | '\'' | '"' -> true
    | _ -> false
  in
  let is_plain = function
    | '"' | '\\' | '`' | '$' | '{' | '}' | '\n' -> false
    | _ -> true
  in
  let rec read i =
    if i >= String.length text then None
    else (
      match text.[i] with
      | '}' -> Some (i + 1)
      | '\\' -> read (i + 2)
      | '"' ->
        (* [${A:-"b"}] *)
        let closing = skip_while text is_plain (i + 1) in
        if starts_at text closing "\"" then read (closing + 1) else None
      | '\'' | '`' | '{' | '\n' -> None
      | '$' when opens_another (i + 1) -> None
      | _ -> read (i + 1))
  in
  read (i + 2)
;;

(* The end of the [`..`] at [i] in double quotes. None when it holds a [\] or a line end. *)
let ticks_past text i =
  let closing =
    skip_while
      text
      (function
        | '`' | '\\' | '\n' -> false
        | _ -> true)
      (i + 1)
  in
  if starts_at text closing "`" then Some (closing + 1) else None
;;

(* The backtick that closes the one in front of [i]. A shell looks for it before it reads
   what is between them. None when a [\] there stands for another one. *)
let rec closing_tick text i ~stop =
  if i >= stop then None
  else (
    match text.[i] with
    | '`' -> Some i
    | '\\' when List.exists (starts_at text (i + 1)) [ "\\"; "`"; "$" ] -> None
    | '\\' -> closing_tick text (i + 2) ~stop
    | _ -> closing_tick text (i + 1) ~stop)
;;

(* The sign that closes the text in single quotes that goes on at [i], or [stop]. *)
let rec closing_quote text i ~escapes ~stop =
  if i >= stop then stop
  else (
    match text.[i] with
    | '\'' -> i
    | '\\' when escapes -> closing_quote text (i + 2) ~escapes ~stop
    | _ -> closing_quote text (i + 1) ~escapes ~stop)
;;

(* A [$'x'] with a [\'] in it. dash knows no [$'x'], and the text ends there for it. *)
let rec holds_escaped_quote text i ~stop =
  i < stop
  &&
  if Char.equal text.[i] '\\'
  then starts_at text (i + 1) "'" || holds_escaped_quote text (i + 2) ~stop
  else holds_escaped_quote text (i + 1) ~stop
;;

let rec comment_past text i ~stop =
  if i < stop && not (is_line_end text.[i]) then comment_past text (i + 1) ~stop else i
;;

let rec holds_line_end text i ~stop =
  i < stop && (Char.equal text.[i] '\n' || holds_line_end text (i + 1) ~stop)
;;

(* Whether a backtick is open, and the place of the one that closes it. *)
type ticks =
  | No_ticks
  | Ticks of int
  | Ticks_around of int (* in front of the [$(] in double quotes that the place is in *)

(* What is open at a place outside of quotes. *)
type opened =
  { parentheses : int
  ; is_sum : bool (* a [((] is one of them *)
  ; ticks : ticks
  ; here_texts : here_text list (* the texts behind this line, the last one first *)
  ; nesting : nesting option
  }

(* The [$(] in double quotes that a place is in. It has quotes of its own, and all of it is a
   part of the text around it. *)
and nesting =
  { outermost : quoted
  ; opened_at : int (* the [$(] in the outermost text *)
  ; around : opened
  }

let nothing_open =
  { parentheses = 0; is_sum = false; ticks = No_ticks; here_texts = []; nesting = None }
;;

type marks =
  { quoted : quoted option array (* the quoted text that each character is in *)
  ; nested : (int, int) Hashtbl.t
    (* the end of each [$(] in double quotes that is in no other one, by its start *)
  ; tick_ends : (int, int) Hashtbl.t
    (* the backtick that closes each one that opens outside of quotes, by the place behind it *)
  ; last_quoted : quoted option
  ; read_to : int
    (* The quotes behind this are not known: a sign there is not read, as the [)] of a [case]
       in a [$(], or no shell reads on. *)
  }

(* The line that ends a text behind a [<<] can be missing. It is looked for in all that
   follows, so only this often: the time stays in line with the length. *)
let most_missing_ends = 8

(* With [~guesses] a sign that is not read counts as a letter. *)
let read_marks text ~guesses =
  let len = String.length text in
  let quoted = Array.make len None in
  let nested = Hashtbl.create 1 in
  let tick_ends = Hashtbl.create 1 in
  let last_quoted = ref None in
  let missing_ends = ref 0 in
  let starts first opener =
    let part = { first; opener; past = first } in
    last_quoted := Some part;
    part
  in
  let mark part i past =
    let past = min past len in
    let marked = Some part in
    for j = i to past - 1 do
      quoted.(j) <- marked
    done;
    part.past <- past
  in
  let mark_nested opened i past =
    match opened.nesting with
    | None -> ()
    | Some { outermost; _ } -> mark outermost i past
  in
  let limit opened =
    match opened.ticks with
    | No_ticks -> len
    | Ticks stop | Ticks_around stop -> stop
  in
  let starts_word i = i = 0 || not (is_word_char text.[i - 1] || is_escaped text (i - 1)) in
  let names_case i =
    starts_word i
    && starts_at text i "case"
    && not (i + 4 < len && is_word_char text.[i + 4])
  in
  (* Without its [)] a [$(] says nothing of the quotes in it. *)
  let ends opened i =
    match opened.nesting with
    | None -> i
    | Some { outermost; opened_at; _ } ->
      Array.fill quoted opened_at (len - opened_at) None;
      outermost.past <- opened_at;
      opened_at
  in
  (* The end of the last of the texts behind the line that ends at [line_past]. *)
  let rec here_texts_past here_texts ~line_past ~is_nested =
    match here_texts with
    | [] -> Some line_past
    | _ :: _ when line_past >= len -> Some len
    | here_text :: later ->
      let first = line_past + 1 in
      let mark_text past =
        if not is_nested
        then mark (starts first (Here { expands = here_text.expands })) first past
      in
      let found =
        if !missing_ends < most_missing_ends then here_text_past text first here_text else None
      in
      (match found with
       | Some (past, line_past) ->
         mark_text past;
         here_texts_past later ~line_past ~is_nested
       | None ->
         incr missing_ends;
         mark_text len;
         if is_nested then None else Some len)
  in
  let rec outside i opened =
    if i >= len then ends opened len
    else (
      match text.[i] with
      | '\\' -> steps_to (i + 2) i opened
      | '`' ->
        (match opened.ticks with
         | Ticks _ -> steps_to (i + 1) i { opened with ticks = No_ticks }
         (* It closes the one in front of the [$(], which is still open. *)
         | Ticks_around _ -> does_not_know i { opened with ticks = No_ticks }
         | No_ticks ->
           (match closing_tick text (i + 1) ~stop:len with
            | Some stop ->
              Hashtbl.replace tick_ends (i + 1) stop;
              steps_to (i + 1) i { opened with ticks = Ticks stop }
            | None -> does_not_know i opened))
      | '"' ->
        mark_nested opened i (i + 1);
        (match opened.nesting with
         | None -> inside (i + 1) opened (starts (i + 1) (Quote Double))
         | Some { outermost; _ } -> inside (i + 1) opened outermost)
      | '\'' -> single_quotes i opened ~first:(i + 1) Single
      | '$' when starts_at text i "$'" -> single_quotes i opened ~first:(i + 2) Escaping
      (* [$$] is a number. In front of a ['] zsh reads the second [$] with the quote. *)
      | '$' when starts_at text i "$$" && not (starts_at text (i + 2) "'") ->
        steps_to (i + 2) i opened
      (* [$(b)#] goes on, and a [#] behind [(b)] starts a comment. *)
      | '#' when starts_at text (i - 1) ")" -> does_not_know i opened
      | '#' when starts_word i ->
        let is_comment =
          match opened.ticks with
          | Ticks _ -> true
          (* Behind a [`b`] the word goes on. *)
          | No_ticks | Ticks_around _ -> not (starts_at text (i - 1) "`")
        in
        let stop = if is_comment then limit opened else i + 1 in
        steps_to (comment_past text (i + 1) ~stop) i opened
      | '(' ->
        let is_sum = opened.is_sum || starts_at text (i + 1) "(" in
        steps_to (i + 1) i { opened with parentheses = opened.parentheses + 1; is_sum }
      | ')' when opened.parentheses > 0 ->
        let parentheses = opened.parentheses - 1 in
        steps_to (i + 1) i { opened with parentheses; is_sum = opened.is_sum && parentheses > 0 }
      | ')' ->
        (match opened.nesting with
         | None -> outside (i + 1) opened
         | Some nesting -> closes_nesting i opened nesting)
      | '<' when starts_at text i "<<<" -> steps_to (i + 3) i opened
      | '<' when starts_at text i "<<" ->
        let found =
          match opened.ticks with
          | No_ticks when not opened.is_sum -> here_text_at text i
          | No_ticks | Ticks _ | Ticks_around _ -> None
        in
        (match found with
         | Some (here_text, past) ->
           steps_to past i { opened with here_texts = here_text :: opened.here_texts }
         | None when guesses -> steps_to (i + 2) i opened
         | None -> ends opened i)
      | '\n' when not (List.is_empty opened.here_texts) ->
        (match opened.ticks with
         (* The line goes on behind the [`..`]. *)
         | Ticks _ -> does_not_know i opened
         | No_ticks | Ticks_around _ ->
           let here_texts = List.rev opened.here_texts in
           let opened = { opened with here_texts = [] } in
           let is_nested = Option.is_some opened.nesting in
           (match here_texts_past here_texts ~line_past:i ~is_nested with
            | Some past -> steps_to past i opened
            | None -> does_not_know i opened))
      (* The [)] behind a pattern of a [case] closes nothing. *)
      | 'c' when Option.is_some opened.nesting && names_case i -> does_not_know i opened
      | _ -> steps_to (i + 1) i opened)

  and steps_to past i opened =
    mark_nested opened i past;
    outside past opened

  and does_not_know i opened = if guesses then steps_to (i + 1) i opened else ends opened i

  and single_quotes i opened ~first quote =
    let stop = limit opened in
    let closing = closing_quote text first ~escapes:(quote = Escaping) ~stop in
    let is_unclear =
      match quote with
      | Escaping when holds_escaped_quote text first ~stop:closing -> true
      | Double | Single | Escaping ->
        (* It hides the start of a text behind a [<<]. *)
        (not (List.is_empty opened.here_texts)) && holds_line_end text first ~stop:closing
    in
    if is_unclear && not guesses
    then ends opened i
    else (
      if Option.is_none opened.nesting then mark (starts first (Quote quote)) first closing;
      steps_to (min (closing + 1) stop) i opened)

  and closes_nesting i opened { outermost; opened_at; around } =
    let is_whole =
      match opened.ticks with
      | No_ticks | Ticks_around _ -> List.is_empty opened.here_texts
      | Ticks _ -> false
    in
    if is_whole || guesses
    then (
      mark outermost i (i + 1);
      if Option.is_none around.nesting then Hashtbl.replace nested opened_at (i + 1);
      (* A guess can have gone over the backtick that closes the one around. *)
      let around = if limit around > i then around else { around with ticks = No_ticks } in
      inside (i + 1) around outermost)
    else ends opened i

  (* In the double quotes that [part] is in. *)
  and inside i opened part =
    if i >= len then ends opened len
    else (
      match text.[i] with
      | '"' ->
        mark_nested opened i (i + 1);
        outside (i + 1) opened
      | '\\' -> goes_on_to (i + 2) i opened part
      | '`' ->
        (match opened.ticks with
         | Ticks _ -> outside i opened
         | Ticks_around _ -> does_not_know_inside i { opened with ticks = No_ticks } part
         | No_ticks ->
           (match ticks_past text i with
            | Some past -> goes_on_to past i opened part
            | None -> does_not_know_inside i opened part))
      | '$' when starts_at text i "$(" ->
        let opened_at =
          match opened.nesting with
          | None -> i
          | Some { opened_at; _ } -> opened_at
        in
        let ticks =
          match opened.ticks with
          | No_ticks -> No_ticks
          | Ticks stop | Ticks_around stop -> Ticks_around stop
        in
        mark part i (i + 2);
        outside
          (i + 2)
          { nothing_open with ticks; nesting = Some { outermost = part; opened_at; around = opened } }
      | '$' when starts_at text i "${" ->
        (match braces_past text i with
         | Some past when past <= limit opened -> goes_on_to past i opened part
         | Some _ | None -> does_not_know_inside i opened part)
      | '$' when starts_at text i "$[" -> does_not_know_inside i opened part
      | '\n' when not (List.is_empty opened.here_texts) -> does_not_know_inside i opened part
      | _ -> goes_on_to (i + 1) i opened part)

  and goes_on_to past i opened part =
    mark part i past;
    inside past opened part

  and does_not_know_inside i opened part =
    if guesses then goes_on_to (i + 1) i opened part else ends opened i
  in
  let read_to = outside 0 nothing_open in
  { quoted; nested; tick_ends; last_quoted = !last_quoted; read_to }
;;

(* What is known of the command that a word is in. *)
type command =
  | First_word (* the word is the first one *)
  | Second_word
  | Says
    (* it runs none of its words: [echo], and a line of a log, of a settings file or of JSON,
       as [INFO: a], [header = a] and [{"a": 1}] *)
  | Runs (* it can do anything with them *)
  | Not_known
    (* behind a [)], a backtick or a [\n] with no quotes, which is a line end in printed JSON *)

(* The part of a word in front of a character. *)
type word =
  { word_from : int
  ; has_quote_sign : bool
  ; has_code_sign : bool (* a [=], or a space or a shell sign that is quoted *)
  ; command : command
  }

(* The words that a header has in front of a value: a shell would run the first of them. *)
let is_a_scheme name =
  List.exists (String.equal (String.lowercase_ascii name)) [ "basic"; "bearer"; "token"; "digest" ]
;;

module Names = Set.Make (String)

(* A text with its quotes read. Every name in the text asks about the same words,
   so what is read of them is kept: the time stays in line with the length. *)
type reading =
  { text : string
  ; marks : marks
  ; guess : reading Lazy.t option (* what the quotes can be, when some are not known *)
  ; words : word array Lazy.t (* for each place in the text, and its end *)
  ; own_names : Names.t Lazy.t
    (* of the whole text that this one is in: a shell can hand on what it knows *)
  ; inside : (int, (reading * int array) option) Hashtbl.t
    (* the quoted texts as a shell gets them, by their start *)
  ; joined : (int, joined) Hashtbl.t (* the text that each of them is a part of, the same way *)
  ; texts_followed : (int, bool) Hashtbl.t (* {!follows_a_text}, by the place *)
  ; line_ends : int array Lazy.t (* {!next_places} of a line end *)
  ; broken_from : int option Lazy.t (* {!last_command} *)
  ; double_ends : int array Lazy.t (* {!ends_a_value} for each quote sign *)
  ; single_ends : int array Lazy.t
  }

(* The quoted texts of one word that a shell joins, as in ['a'"b"c]. *)
and joined =
  { joined_from : int
  ; places : int array (* where each character from there on is in the joined text *)
  ; is_argument : bool (* and not a text behind a [<<] *)
  ; inner : reading Lazy.t
  }

let quoted_at { marks = { quoted; _ }; _ } i =
  if i >= 0 && i < Array.length quoted then quoted.(i) else None
;;

let is_quoted reading i = Option.is_some (quoted_at reading i)

(* The command at [i], where a word starts, from the word in front of it. *)
let command_at text i { word_from; command; _ } =
  let behind_a_word word =
    match command with
    | First_word when String.equal word "" || opens_a_command word -> First_word
    | First_word when String.equal word "echo" || String.ends_with ~suffix:":" word -> Says
    | First_word -> Second_word
    | Second_word when String.equal word "" -> Second_word
    | Second_word when String.equal word "=" -> Says
    | Second_word -> Runs
    | (Says | Runs | Not_known) as command -> command
  in
  match text.[i - 1] with
  | '\n' -> First_word
  | (';' | '|' | '&' | '(') when not (ends_a_redirect text i) -> First_word
  | ')' | '`' -> Not_known
  | c when is_space c -> behind_a_word (String.sub text word_from (i - 1 - word_from))
  | _ ->
    (match command with
     | First_word | Second_word -> Not_known
     | (Says | Runs | Not_known) as command -> command)
;;

(* Where the word that goes on at each place, outside of quotes, starts. *)
let read_words text ~is_quoted =
  let len = String.length text in
  let words =
    Array.make
      (len + 1)
      { word_from = 0; has_quote_sign = false; has_code_sign = false; command = First_word }
  in
  let is_escaped = ref false in
  for i = 1 to len do
    let c = text.[i - 1] in
    let goes_on = is_word_char c || is_quoted (i - 1) || !is_escaped in
    let is_written_end =
      !is_escaped && (Char.equal c 'n' || Char.equal c 'r') && not (is_quoted (i - 1))
    in
    words.(i)
      <- (if Char.equal c '\n' && !is_escaped then words.(i - 2)
          else if goes_on
          then (
            let word = words.(i - 1) in
            { word with
              has_quote_sign = word.has_quote_sign || Char.equal c '"' || Char.equal c '\''
            ; has_code_sign = word.has_code_sign || Char.equal c '=' || not (is_word_char c)
            ; command = (if is_written_end then Not_known else word.command)
            })
          else
            { word_from = i
            ; has_quote_sign = false
            ; has_code_sign = false
            ; command = command_at text i words.(i - 1)
            });
    is_escaped := Char.equal c '\\' && not !is_escaped
  done;
  words
;;

let word_at reading i = (Lazy.force reading.words).(i)

let quote_sign = Re.(compile (alt [ str "\\\n"; set "\"'\\" ]))
let without_quote_signs text = Re.replace_string quote_sign ~by:"" text

(* A text in quotes can hold others, as in [bash -c "ssh h 'run'"], and each is read again. A
   deeper one than this is not looked for, so that the time stays in line with the length. *)
let deepest_text = 8

let add_quoted_part out text nested ({ first; opener; past } : quoted) =
  let rec loop i =
    if i < past
    then (
      let next = if i + 1 < past then Some text.[i + 1] else None in
      let escape shown =
        Option.iter (Buffer.add_char out) shown;
        loop (i + 2)
      in
      match opener, text.[i], next with
      | (Quote Double | Here { expands = true }), '\\', Some '\n' -> escape None
      | Quote Double, '\\', Some '"'
      | (Quote Double | Here { expands = true }), '\\', Some ('\\' | '$' | '`')
      | Quote Escaping, '\\', Some ('"' | '\\' | '\'') -> escape next
      | Quote Escaping, '\\', Some 'n' -> escape (Some '\n')
      | Quote Escaping, '\\', Some 't' -> escape (Some '\t')
      | Quote Double, '$', Some '(' ->
        let stop = min past (Option.value (Hashtbl.find_opt nested i) ~default:(i + 1)) in
        let stop = max (i + 1) stop in
        Buffer.add_substring out text i (stop - i);
        loop stop
      | (Quote (Double | Single | Escaping) | Here { expands = true | false }), c, (Some _ | None)
        ->
        Buffer.add_char out c;
        loop (i + 1))
  in
  loop first
;;

type shell_word =
  { value : string
  ; source_at : int
  ; source_past : int
  ; has_quote : bool
  ; starts_with_assign : bool
  }

type shell_token =
  | Word of shell_word
  | LParen
  | RParen
  | Newline
  | Sep
  | Redir

let is_env_var_start = function
  | 'a' .. 'z' | 'A' .. 'Z' | '_' -> true
  | _ -> false
;;

let is_env_var_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> true
  | _ -> false
;;

let is_valid_var_name s =
  let len = String.length s in
  len > 0
  && is_env_var_start s.[0]
  &&
  let rec loop i = i >= len || (is_env_var_char s.[i] && loop (i + 1)) in
  loop 1
;;

let is_valid_fn_name s =
  String.length s > 0
  && not
       (String.exists
          (function
            | ' ' | '\t' | '\r' | '\n' | ';' | '|' | '&' | '(' | ')' | '{' | '}' | '<' | '>' | '='
            | ',' | '$' -> true
            | _ -> false)
          s)
;;

let tokenize_shell text (marks : marks) =
  let len = String.length text in
  let is_digit = function
    | '0' .. '9' -> true
    | _ -> false
  in
  let is_redir_start i = starts_at text i "<" || starts_at text i ">" in
  let redir_past i =
    if starts_at text i "<<-" || starts_at text i "<<<" || starts_at text i "&>>" then i + 3
    else if List.exists (starts_at text i) [ "<<"; ">>"; "<>"; "<&"; ">&"; ">|"; "&>" ] then i + 2
    else i + 1
  in
  let read_word start =
    let out = Buffer.create 16 in
    let quoted = ref false in
    let has_unquoted_equals = ref false in
    let starts_with_assign = ref false in
    let rec loop j =
      if j >= len then j
      else (
        match marks.quoted.(j) with
        | Some { opener = Here _; _ } -> j
        | Some ({ opener = Quote _; past; _ } as part) ->
          quoted := true;
          add_quoted_part out text marks.nested part;
          loop (max (j + 1) past)
        | None ->
          (match text.[j] with
           | c when is_space c || is_line_end c || is_shell_sign c -> j
           | '\\' ->
             if j + 1 >= len then len
             else if Char.equal text.[j + 1] '\n' then loop (j + 2)
             else (
               quoted := true;
               Buffer.add_char out text.[j + 1];
               loop (j + 2))
           | '"' | '\'' ->
             quoted := true;
             loop (j + 1)
           | '$' when starts_at text j "$'" || starts_at text j "$\"" ->
             quoted := true;
             loop (j + 2)
           | '=' ->
             if (not !has_unquoted_equals) && not !quoted
             then starts_with_assign := is_valid_var_name (Buffer.contents out);
             has_unquoted_equals := true;
             Buffer.add_char out '=';
             loop (j + 1)
           | c ->
             Buffer.add_char out c;
             loop (j + 1)))
    in
    let past = loop start in
    ( { value = Buffer.contents out
      ; source_at = start
      ; source_past = past
      ; has_quote = !quoted
      ; starts_with_assign = !starts_with_assign
      }
    , past )
  in
  let rec scan i ~tick_stop acc =
    if i >= len then List.rev acc
    else (
      match marks.quoted.(i) with
      | Some { opener = Here _; past; _ } -> scan (max (i + 1) past) ~tick_stop (Newline :: acc)
      | Some { opener = Quote _; _ } ->
        let word, past = read_word i in
        scan (max (i + 1) past) ~tick_stop (Word word :: acc)
      | None ->
        (match text.[i] with
         | c when is_space c -> scan (i + 1) ~tick_stop acc
         | '\\' when starts_at text i "\\\n" -> scan (i + 2) ~tick_stop acc
         | c when is_line_end c -> scan (i + 1) ~tick_stop (Newline :: acc)
         | '#' when not (starts_at text (i - 1) "`" || starts_at text (i - 1) ")") ->
           let stop = Option.value tick_stop ~default:len in
           scan (comment_past text (i + 1) ~stop) ~tick_stop acc
         | '`' ->
           let tick_stop =
             match tick_stop with
             | Some stop when i = stop -> None
             | Some _ | None -> Hashtbl.find_opt marks.tick_ends (i + 1)
           in
           scan (i + 1) ~tick_stop (Sep :: acc)
         | '&' when starts_at text i "&>" -> scan (redir_past i) ~tick_stop (Redir :: acc)
         | ';' | '&' | '|' -> scan (i + 1) ~tick_stop (Sep :: acc)
         | '(' -> scan (i + 1) ~tick_stop (LParen :: acc)
         | ')' -> scan (i + 1) ~tick_stop (RParen :: acc)
         | '<' | '>' -> scan (redir_past i) ~tick_stop (Redir :: acc)
         | c when is_digit c ->
           let past_digits = skip_while text is_digit i in
           if past_digits < len
              && Option.is_none marks.quoted.(past_digits)
              && is_redir_start past_digits
           then scan (redir_past past_digits) ~tick_stop (Redir :: acc)
           else (
             let word, past = read_word i in
             scan (max (i + 1) past) ~tick_stop (Word word :: acc))
         | _ ->
           let word, past = read_word i in
           scan (max (i + 1) past) ~tick_stop (Word word :: acc)))
  in
  scan 0 ~tick_stop:None []
;;

type cmd_pos =
  | Cmd_start
  | After_prefix
  | In_alias
  | In_args of
      { prev : string
      ; words : string list
      }

let opens_shell_command = function
  | "if" | "then" | "else" | "elif" | "do" | "while" | "until" | "{" | "!" | "time" | "coproc" ->
    true
  | _ -> false
;;

let is_command_prefix = function
  | "builtin" | "command" | "eval" | "nocorrect" | "noglob" -> true
  | _ -> false
;;

let fn_parens_tail = function
  | LParen :: rest ->
    (match rest with
     | RParen :: tail -> Some tail
     | LParen :: _ | Word _ :: _ | Newline :: _ | Sep :: _ | Redir :: _ | [] -> None)
  | RParen :: _ | Word _ :: _ | Newline :: _ | Sep :: _ | Redir :: _ | [] -> None
;;

let starts_fn_body_after_parens = function
  | LParen :: _ | Newline :: _ -> true
  | Word { value; _ } :: _ ->
    String.length value > 0
    && (match value.[0] with
        | '=' | ':' | ',' | ';' | ')' | '.' -> false
        | _ -> true)
  | RParen :: _ | Sep :: _ | Redir :: _ | [] -> false
;;

let starts_fn_body_after_keyword = function
  | LParen :: rest ->
    (match rest with
     | RParen :: tail -> starts_fn_body_after_parens tail
     | LParen :: _ | Word _ :: _ | Newline :: _ | Sep :: _ | Redir :: _ | [] -> true)
  | Newline :: _ -> true
  | Word { value; has_quote; _ } :: _ ->
    (not has_quote)
    && List.exists
         (String.equal value)
         [ "{"; "[["; "if"; "for"; "while"; "until"; "case"; "select"; "repeat"; "foreach" ]
  | RParen :: _ | Sep :: _ | Redir :: _ | [] -> false
;;

let starts_compound_body = function
  | LParen :: _ -> true
  | Word { value; has_quote; _ } :: _ -> (not has_quote) && String.equal value "{"
  | Newline :: _ | RParen :: _ | Sep :: _ | Redir :: _ | [] -> false
;;

let collect_tokens tokens names =
  let add name = if is_valid_fn_name name then names := Names.add name !names in
  let rec loop pos ~after_redir ~paren_depth = function
    | [] -> ()
    | Redir :: rest -> loop pos ~after_redir:true ~paren_depth rest
    | Word _ :: rest when after_redir -> loop pos ~after_redir:false ~paren_depth rest
    | (Newline | Sep) :: rest -> loop Cmd_start ~after_redir:false ~paren_depth rest
    | LParen :: rest -> loop Cmd_start ~after_redir:false ~paren_depth:(paren_depth + 1) rest
    | RParen :: rest ->
      if paren_depth > 0
      then
        loop
          (In_args { prev = ")"; words = [] })
          ~after_redir:false
          ~paren_depth:(paren_depth - 1)
          rest
      else loop Cmd_start ~after_redir:false ~paren_depth:0 rest
    | Word w :: rest ->
      (match fn_parens_tail rest with
       | Some tail ->
         (match pos with
          | Cmd_start when is_valid_fn_name w.value && starts_fn_body_after_parens tail ->
            add w.value;
            loop Cmd_start ~after_redir:false ~paren_depth tail
          | In_args { prev; words }
            when (not (String.equal prev "new" || String.equal prev "="))
                 && is_valid_fn_name w.value
                 && starts_compound_body tail ->
            List.iter add (w.value :: words);
            loop Cmd_start ~after_redir:false ~paren_depth tail
          | Cmd_start | After_prefix | In_alias | In_args _ ->
            loop (In_args { prev = ")"; words = [] }) ~after_redir:false ~paren_depth tail)
       | None ->
         (match pos with
          | Cmd_start ->
            if (not w.has_quote) && String.equal w.value "function"
            then (
              match rest with
              | Word name :: after
                when is_valid_fn_name name.value && starts_fn_body_after_keyword after ->
                add name.value;
                let after = Option.value (fn_parens_tail after) ~default:after in
                loop Cmd_start ~after_redir:false ~paren_depth after
              | Word _ :: _ | LParen :: _ | RParen :: _ | Newline :: _ | Sep :: _ | Redir :: _ | []
                ->
                loop
                  (In_args { prev = w.value; words = [ w.value ] })
                  ~after_redir:false
                  ~paren_depth
                  rest)
            else if (not w.has_quote) && opens_shell_command w.value
            then loop Cmd_start ~after_redir:false ~paren_depth rest
            else if String.equal w.value "alias"
            then loop In_alias ~after_redir:false ~paren_depth rest
            else if w.starts_with_assign || is_command_prefix w.value
            then loop After_prefix ~after_redir:false ~paren_depth rest
            else
              loop
                (In_args { prev = w.value; words = [ w.value ] })
                ~after_redir:false
                ~paren_depth
                rest
          | After_prefix ->
            if String.equal w.value "alias"
            then loop In_alias ~after_redir:false ~paren_depth rest
            else if w.starts_with_assign || is_command_prefix w.value
            then loop After_prefix ~after_redir:false ~paren_depth rest
            else
              loop
                (In_args { prev = w.value; words = [ w.value ] })
                ~after_redir:false
                ~paren_depth
                rest
          | In_alias ->
            (match String.index_opt w.value '=' with
             | Some eq when eq > 0 ->
               names := Names.add "alias" !names;
               names := Names.add (String.sub w.value 0 eq) !names
             | Some _ | None ->
               if not (String.starts_with ~prefix:"-" w.value)
               then names := Names.add "alias" !names);
            loop In_alias ~after_redir:false ~paren_depth rest
          | In_args { words; _ } ->
            let words = if is_valid_fn_name w.value then w.value :: words else words in
            loop (In_args { prev = w.value; words }) ~after_redir:false ~paren_depth rest))
  in
  loop Cmd_start ~after_redir:false ~paren_depth:0 tokens
;;

(* The names that unquoted shell code gives a meaning of its own: [Bearer() { "$@"; }],
   [function Bearer {] and [alias Cookie:='']. Quoted data such as [-m 'Bearer() { :; }'],
   comments and heredoc bodies are skipped so they never mask or expose later tokens. In
   [() => x], [f();], [a = f()] and [new Token()] of another language there is none. An [alias]
   counts as one itself when given a non-option argument: a variable can hold the names that it
   sets. *)
let own_names =
  let rec collect text (marks : marks) ~depth names =
    collect_tokens (tokenize_shell text marks) names;
    if depth > 0
    then
      Hashtbl.iter
        (fun opened_at stop ->
           let inner_start = opened_at + 2 in
           let inner_len = stop - 1 - inner_start in
           if inner_len > 0
           then (
             let sub = String.sub text inner_start inner_len in
             let sub_marks = read_marks sub ~guesses:true in
             collect sub sub_marks ~depth:(depth - 1) names))
        marks.nested
  in
  fun text (marks : marks) ->
    let names = ref Names.empty in
    collect text marks ~depth:deepest_text names;
    !names
;;

(* Where the last command starts, when a quote in it opens a text that has no end, as the one of
   [don't] in a program text. No shell runs that command. *)
let last_command text ({ quoted; last_quoted; _ } : marks) =
  let starts_a_line i =
    i = 0
    || (Char.equal text.[i - 1] '\n'
        && Option.is_none quoted.(i - 1)
        && not (is_escaped text (i - 1)))
  in
  let rec line_start i = if starts_a_line i then i else line_start (i - 1) in
  match last_quoted with
  | Some { first; past; _ } when past = String.length text -> Some (line_start first)
  | Some _ | None -> None
;;

(* For each place the next character that [accepts] takes, or the end of the text. *)
let next_places text accepts =
  let len = String.length text in
  let places = Array.make (len + 1) len in
  for i = len - 1 downto 0 do
    places.(i) <- (if accepts text.[i] then i else places.(i + 1))
  done;
  places
;;

(* [sign], and what ends a value or says that the text is more than one. *)
let ends_a_value ~sign c =
  Char.equal c sign || (not (is_word_char c)) || is_more_than_a_value c
;;

let rec read text ~guesses ~parent_own_names =
  let marks = read_marks text ~guesses in
  let is_quoted i = Option.is_some marks.quoted.(i) in
  let words = lazy (read_words text ~is_quoted) in
  let guess =
    if guesses || marks.read_to = String.length text then None
    else Some (lazy (read text ~guesses:true ~parent_own_names))
  in
  let own_names =
    match guess with
    | Some g -> lazy (Lazy.force (Lazy.force g).own_names)
    | None ->
      lazy
        (let local = own_names text marks in
         let parent = Lazy.force parent_own_names in
         if Names.is_empty local then parent
         else if Names.is_empty parent then local
         else Names.union parent local)
  in
  { text
  ; marks
  ; guess
  ; words
  ; own_names
  ; inside = Hashtbl.create 1
  ; joined = Hashtbl.create 1
  ; texts_followed = Hashtbl.create 1
  ; line_ends = lazy (next_places text is_line_end)
  ; broken_from = lazy (last_command text marks)
  ; double_ends = lazy (next_places text (ends_a_value ~sign:'"'))
  ; single_ends = lazy (next_places text (ends_a_value ~sign:'\''))
  }
;;

let read_quotes text = read text ~guesses:false ~parent_own_names:(Lazy.from_val Names.empty)

(* A text in quotes in the text of a reading. *)
let read_inside { own_names; _ } text = read text ~guesses:false ~parent_own_names:own_names
let defines_no_name { own_names; _ } = Names.is_empty (Lazy.force own_names)

(* The quoted text as a shell gives it to the command, and the place in it of each character.
   What stands in a [$(] is a command of its own and stays as it is. None when a [$'x'] has an
   escape that is not read here: [\x3e] is a [>]. *)
let without_quoting { text; marks = { nested; _ }; _ } { first; opener; past } =
  let out = Buffer.create (past - first) in
  let places = Array.make (past - first + 1) 0 in
  let place i = places.(i - first) <- Buffer.length out in
  let rec read i =
    place i;
    if i >= past then Some (Buffer.contents out, places)
    else (
      let next = if i + 1 < past then Some text.[i + 1] else None in
      let escape shown =
        place (i + 1);
        Option.iter (Buffer.add_char out) shown;
        read (i + 2)
      in
      match opener, text.[i], next with
      | (Quote Double | Here { expands = true }), '\\', Some '\n' -> escape None
      | Quote Double, '\\', Some '"'
      | (Quote Double | Here { expands = true }), '\\', Some ('\\' | '$' | '`')
      | Quote Escaping, '\\', Some ('"' | '\\' | '\'') -> escape next
      | Quote Escaping, '\\', Some 'n' -> escape (Some '\n')
      | Quote Escaping, '\\', Some 't' -> escape (Some '\t')
      | Quote Escaping, '\\', _ -> None
      | Quote Double, '$', Some '(' ->
        let stop = Option.value (Hashtbl.find_opt nested i) ~default:(i + 1) in
        for j = i to stop - 1 do
          place j;
          Buffer.add_char out text.[j]
        done;
        read stop
      | (Quote (Double | Single | Escaping) | Here _), c, _ ->
        Buffer.add_char out c;
        read (i + 1))
  in
  read first
;;

(* {1 [name: value]} *)

(* The start of the quote signs that end at [past]. *)
let rec back_quote_signs text past =
  if past > 0 && (Char.equal text.[past - 1] '"' || Char.equal text.[past - 1] '\'')
  then back_quote_signs text (back_while text (Char.equal '\\') (past - 1))
  else past
;;

(* [\n] as it is written in [printf 'user: a\npassword: b\n']. *)
let is_written_break text i = List.exists (starts_at text i) [ "\\n"; "\\r"; "\\t" ]

let ends_an_entry = function
  | ',' | '}' | ']' -> true
  | _ -> false
;;

type mapped =
  { value : int * int
  ; in_mapping : bool
    (* a [,], a [}] or a [\]] behind it: no program has such a name, or the text is cut
       off in it: nothing runs *)
  }

(* The value at [from], when it is one word and all of it. [around] is the sign of the
   quoted text that [from] is in. *)
let mapped_value reading ~cut ~around from =
  let text = reading.text in
  let len = String.length text in
  let is_end c = is_space c || is_line_end c || is_shell_sign c || is_quote_sign c in
  let rec word_stop i = if i < len && not (is_end text.[i]) then word_stop (i + 1) else i in
  let first = skip_quote_signs text from in
  let is_quoted = first > from in
  (* The innermost quote sign in front of the value, which has to close it. *)
  let sign =
    let start = if is_quoted then max from (back_while text (Char.equal '\\') (first - 1)) else first in
    String.sub text start (first - start)
  in
  let stop = word_stop first in
  (* [Bearer x]: the scheme is no secret, and what is behind it is one. *)
  let first, stop =
    let next = after_separators text ~from:stop |> fst in
    match String.lowercase_ascii (String.sub text first (stop - first)) with
    | "bearer" | "basic" when next > stop && word_stop next > next -> next, word_stop next
    | _ -> first, stop
  in
  let last_at stop =
    if is_quoted then stop else max first (back_while text ends_an_entry stop)
  in
  (* A [\\] at the end is the first character of a sign. *)
  let is_cut_at stop = cut && back_while text is_quote_sign len <= stop in
  let is_closed_at stop =
    let behind = skip_quote_signs text stop in
    behind = len
    ||
    match text.[behind] with
    | '(' -> false
    | '\\' -> is_written_break text behind
    | c -> is_space c || is_line_end c || is_shell_sign c || ends_an_entry c
  in
  (* In ["it's"] and ["password: it's"] the other quote sign is a character of the
     value. *)
  let stop =
    let closing = if String.equal sign "" then around else sign in
    if String.length closing <> 1 || last_at stop < stop || is_cut_at stop || is_closed_at stop
    then stop
    else (
      let ends = if String.equal closing "\"" then reading.double_ends else reading.single_ends in
      let past = (Lazy.force ends).(stop) in
      let ends_value =
        past = len
        || starts_at text past closing
        || ((not is_quoted) && not (is_more_than_a_value text.[past]))
      in
      if ends_value && is_closed_at past then past else stop)
  in
  let last = last_at stop in
  let is_cut = is_cut_at stop in
  let ends_entry = last < stop in
  let behind = skip_quote_signs text stop in
  let is_all = ends_entry || is_cut || is_closed_at stop in
  let is_shown =
    last = first
    || names_a_file text first
    || (match text.[first] with
        | '[' | '{' -> true
        | '-' | '.' | '%' -> not is_quoted
        | _ -> false)
    || String.exists is_more_than_a_value (String.sub text first (last - first))
  in
  if (is_cut || starts_at text stop sign) && is_all && not is_shown
  then
    Some
      { value = first, last
      ; in_mapping = ends_entry || is_cut || (behind < len && ends_an_entry text.[behind])
      }
  else None
;;

(* Whether the quoted text is the first part of its word. A shell that reads the word again
   sees the parts as one text: [bash -c "sudo "-p" password: run"]. *)
let is_glued reading i = (word_at reading i).has_quote_sign

(* The innermost quoted text around [i], and where [i] and [start], which is not
   in front of it, are in it; none if the text is only a part of its word. A shell
   can read that text again, as [bash -c] and [ssh] do. *)
let innermost reading i ~start =
  let inside reading part =
    match Hashtbl.find_opt reading.inside part.first with
    | Some inside -> inside
    | None ->
      let inside =
        without_quoting reading part
        |> Option.map (fun (text, places) -> read_inside reading text, places)
      in
      Hashtbl.add reading.inside part.first inside;
      inside
  in
  let is_a_part reading { first; opener; _ } =
    match opener with
    | Quote _ -> is_glued reading (first - 1)
    | Here _ -> false
  in
  let rec read reading i ~start ~depth =
    match quoted_at reading i with
    | None -> Some (reading, i, start)
    | Some part when depth = 0 || is_a_part reading part -> None
    | Some part ->
      (match inside reading part with
       | None -> None
       | Some (inner, places) ->
         let place i = places.(min (i - part.first) (Array.length places - 1)) in
         read inner (place i) ~start:(place start) ~depth:(depth - 1))
  in
  read reading i ~start ~depth:deepest_text
;;

(* A word that takes the next one as its value, or says that code is next. *)
let takes_the_next_word word =
  (String.starts_with ~prefix:"-" word
   && String.exists (function 'a' .. 'z' | 'A' .. 'Z' -> true | _ -> false) word
   && not (String.contains word '='))
  || List.exists
       (String.equal word)
       [ "if"; "elif"; "while"; "and"; "or"; "not"; "in"; "is"; "lambda" ]
;;

(* [-n], [-e], [-E], or more of these in one word. *)
let is_echo_option word =
  String.length word > 1
  && Char.equal word.[0] '-'
  && String.for_all
       (function 'n' | 'e' | 'E' -> true | _ -> false)
       (String.sub word 1 (String.length word - 1))
;;

(* The end of the word in front of the spaces that end at [i], and whether there
   are any. *)
let before_unquoted_spaces reading i =
  let text = reading.text in
  let rec loop i ~spaced =
    if starts_at text (i - 2) "\\\n" then loop (i - 2) ~spaced
    else if i > 0
            && is_space text.[i - 1]
            && not (is_quoted reading (i - 1) || is_escaped text (i - 1))
    then loop (i - 1) ~spaced:true
    else i, spaced
  in
  loop i ~spaced:false
;;

(* Whether the word that ends at [past] is an option of [echo], and that [echo] is
   what runs. It takes no value for these, and prints all that is behind them. Where
   the quotes are not known, the word may be a part of another. *)
let rec is_option_of_echo reading past =
  let start = (word_at reading past).word_from in
  is_echo_option (String.sub reading.text start (past - start))
  && past <= reading.marks.read_to
  &&
  let past = fst (before_unquoted_spaces reading start) in
  let start = (word_at reading past).word_from in
  (String.equal (String.sub reading.text start (past - start)) "echo"
   && starts_a_command reading start)
  || is_option_of_echo reading past

and starts_a_command reading i =
  let text = reading.text in
  let past = fst (before_unquoted_spaces reading i) in
  past = 0
  ||
  match text.[past - 1] with
  | '\n' -> true
  | ';' | '|' | '&' | '(' -> not (is_escaped text (past - 1) || ends_a_redirect text past)
  | _ ->
    let start = (word_at reading past).word_from in
    opens_a_command (String.sub text start (past - start)) && starts_a_command reading start
;;

(* Whether the word behind the one at [i], which is not quoted, is a value there
   and no program. In [sudo -p password: run], [> password: run] and
   [A=password: run] it is what runs, and in [if token: run] it is code. *)
let rec follows_a_text reading i =
  match Hashtbl.find_opt reading.texts_followed i with
  | Some follows -> follows
  | None ->
    let follows = read_what_is_before reading i in
    Hashtbl.add reading.texts_followed i follows;
    follows

and read_what_is_before reading i =
  let text = reading.text in
  (* A file that a redirect names says nothing: the word in front of it is read. *)
  let rec leaves_a_text past =
    let start = (word_at reading past).word_from in
    start = past
    ||
    let bare = min past (skip_quote_signs text start) in
    ((not (takes_the_next_word (String.sub text bare (past - bare))))
     || is_option_of_echo reading past)
    &&
    let before = fst (before_unquoted_spaces reading start) in
    (not (ends_a_redirect text before))
    ||
    let operator =
      back_while text (function '<' | '>' | '&' | '|' | '-' | '0' .. '9' -> true | _ -> false) before
    in
    leaves_a_text (fst (before_unquoted_spaces reading operator))
  in
  let past, spaced = before_unquoted_spaces reading i in
  past = 0
  || (is_line_end text.[past - 1] && not (is_quoted reading (past - 1)))
  || ((not (ends_a_redirect text past))
      &&
      if spaced then leaves_a_text past
      else (
        match text.[past - 1] with
        | ';' | '|' | '&' | '(' -> not (is_escaped text (past - 1))
        | '{' | '[' | ',' ->
          (* [{user: a,password: b}] *)
          (past <= reading.marks.read_to || not (word_at reading past).has_quote_sign)
          && goes_on_in_a_text reading past
        (* A [)] and a backtick can close a part of the word: [A=$(b)password: run]. *)
        | _ -> false))

(* Whether the word that goes on at [i] is no program and gives none a name. One
   with a quoted space can be more words to a shell that reads it again. *)
and goes_on_in_a_text reading i =
  let { word_from; has_code_sign; _ } = word_at reading i in
  word_from < i
  && (not (Char.equal reading.text.[word_from] '-'))
  && (not has_code_sign)
  && follows_a_text reading word_from
;;

(* Whether the quote signs from [opening] to [start] open a text: in
   [A="b "password: run] they close one. *)
let opens_a_text reading ~opening ~start =
  let text = reading.text in
  let sign = text.[start - 1] in
  let signs =
    String.fold_left
      (fun n c -> if Char.equal c sign then n + 1 else n)
      0
      (String.sub text opening (start - opening))
  in
  is_quoted reading start
  && signs mod 2 = 1
  && (opening = 0
      ||
      match text.[opening - 1] with
      | '=' | ':' | ',' | '{' | '[' -> true
      | c -> not (is_word_char c))
  && not (is_glued reading opening)
;;

(* Signs that leave a text as it is where they stand on both sides of a name, in
   quotes or not: [A="$(b) ""password": run] has others. *)
let is_a_pair ~before ~after =
  String.equal before after
  &&
  match String.index_opt before '"', String.index_opt before '\'' with
  | Some i, None -> i = String.length before - 1
  | None, Some _ -> String.equal before "'"
  | None, None | Some _, Some _ -> false
;;

(* Whether the name from [start], with the quote signs [before] and [after] it,
   can have a value behind a space. *)
let names_a_text reading ~start ~before ~after =
  match innermost reading (start - String.length before) ~start with
  | None -> false
  | Some (reading, at, start) ->
    let text = reading.text in
    let is_read = at < reading.marks.read_to in
    let line_starts_at i =
      i = 0 || (is_line_end text.[i - 1] && not (starts_at text (i - 2) "\\"))
    in
    (match String.equal after "", at < start with
     (* The quote sign in front of the name closes this text. *)
     | _ when start >= String.length text -> false
     | true, true ->
       opens_a_text reading ~opening:at ~start
       || (* A sign behind a [\\] is a character of the word. *)
       (is_read
        && is_escaped text (start - 1)
        && (not (is_quoted reading start))
        && follows_a_text reading at)
     | false, false -> false
     | false, true -> (is_read || is_a_pair ~before ~after) && follows_a_text reading at
     | true, false ->
       (* A line of a patch starts with [+] or [-]. *)
       if Char.equal text.[start] '-' then line_starts_at start
       else if start > 0 && Char.equal text.[start - 1] '+' then line_starts_at (start - 1)
       else follows_a_text reading start)
;;

(* Whether the name from [start], behind a written break, is on a line of a text.
   In [printf 'user: a\npassword: b'] it is. A shell that reads
   ['A=a\npassword: run'] sees one word before what runs. *)
let names_a_line reading ~start =
  is_quoted reading start
  &&
  match innermost reading start ~start with
  | None -> false
  | Some (reading, _, start) ->
    follows_a_text reading start || goes_on_in_a_text reading start
;;

(* {1 The text that a program gets} *)

(* What stands between two texts of one word, as in [{"a":"b","c":"d"}]. *)
let divides_texts = function
  | '=' | ':' | ',' | '{' | '}' | '[' | ']' | '+' -> true
  | _ -> false
;;

(* The end of the text that goes on at [i] in its word, and the quoted texts that are joined in
   it. One in a [${..}] is no part of it. *)
let part_past reading i =
  let text = reading.text in
  let len = String.length text in
  let rec read i parts =
    match quoted_at reading i with
    | Some part -> read part.past (part :: parts)
    | None ->
      if i >= len || not (is_word_char text.[i]) then i, parts
      else (
        match text.[i] with
        | '\\' -> read (min len (i + 2)) parts
        | '[' when starts_at text i mask -> read (i + String.length mask) parts
        | '$' when starts_at text i "${" ->
          (match braces_past text i with
           | Some past -> read past parts
           | None -> read (i + 1) parts)
        | c when divides_texts c -> i, parts
        | _ -> read (i + 1) parts)
  in
  read i []
;;

let goes_on reading i =
  i < String.length reading.text && (is_quoted reading i || is_word_char reading.text.[i])
;;

(* The end of the word that goes on at [i]. *)
let rec word_past reading i =
  let past, _ = part_past reading i in
  if goes_on reading past then word_past reading (past + 1) else past
;;

(* The text from [joined_from] to [past] as the program gets it. *)
let join reading ~joined_from ~past ~is_argument =
  let text = reading.text in
  let out = Buffer.create (past - joined_from) in
  let places = Array.make (past - joined_from + 1) 0 in
  let place i place_in_text = places.(i - joined_from) <- place_in_text in
  let rec read i =
    let from = Buffer.length out in
    place i from;
    if i < past
    then (
      match quoted_at reading i with
      | Some part ->
        (match without_quoting reading part with
         | Some (shown, inner) ->
           Array.iteri (fun k place_in_part -> place (part.first + k) (from + place_in_part)) inner;
           Buffer.add_string out shown
         | None ->
           for j = part.first to part.past do
             place j (from + j - part.first)
           done;
           Buffer.add_substring out text part.first (part.past - part.first));
        read part.past
      | None ->
        (match text.[i] with
         | '\\' when i + 1 < past ->
           place (i + 1) from;
           if not (Char.equal text.[i + 1] '\n') then Buffer.add_char out text.[i + 1];
           read (i + 2)
         | '"' | '\'' -> read (i + 1)
         | '$' when i + 1 < past && List.exists (starts_at text (i + 1)) [ "\""; "'" ] ->
           read (i + 1)
         | c ->
           Buffer.add_char out c;
           read (i + 1)))
  in
  read joined_from;
  let shown = Buffer.contents out in
  { joined_from; places; is_argument; inner = lazy (read_inside reading shown) }
;;

(* The end of the word that goes on at [i]. Each quoted text in it is kept with those that it is
   joined with, all at once: a word can hold many of them, and each of them asks. *)
let rec join_word reading i =
  let past, parts = part_past reading i in
  (match parts with
   | [] -> ()
   | { opener; _ } :: _ ->
     let is_argument =
       match opener with
       | Quote _ -> true
       | Here _ -> false
     in
     let joined = join reading ~joined_from:i ~past ~is_argument in
     List.iter (fun { first; _ } -> Hashtbl.replace reading.joined first joined) parts);
  if goes_on reading past then join_word reading (past + 1) else past
;;

let join_words reading =
  let rec read i = if i < String.length reading.text then read (join_word reading i + 1) in
  read 0
;;

(* The text that the program gets the quoted one in. *)
let text_around reading { first; past; _ } =
  if Hashtbl.length reading.joined = 0 then join_words reading;
  match Hashtbl.find_opt reading.joined first with
  | Some joined -> joined
  | None ->
    (* It stands in a [${..}]. *)
    let joined = join reading ~joined_from:first ~past ~is_argument:true in
    Hashtbl.replace reading.joined first joined;
    joined
;;

let place_inside { joined_from; places; _ } i =
  places.(max 0 (min (i - joined_from) (Array.length places - 1)))
;;

(* The other way round: the end of the first [stop] characters of the joined text. *)
let place_around { joined_from; places; _ } stop =
  let rec search low high =
    if low >= high
    then joined_from + low
    else (
      let middle = (low + high) / 2 in
      if places.(middle) < stop then search (middle + 1) high else search low middle)
  in
  search 0 (Array.length places - 1)
;;

(* Whether the quotes around [i] are the ones a shell sees. Of a text that goes on behind
   [read_to] they are not known. *)
let knows reading i =
  Option.is_none reading.guess
  || (i < reading.marks.read_to
      &&
      match quoted_at reading i with
      | Some { past; _ } -> past < reading.marks.read_to
      | None -> true)
;;

let known_or_guessed reading i =
  match reading.guess with
  | Some guess when not (knows reading i) -> Lazy.force guess
  | Some _ | None -> reading
;;

(* {1 The flags that a header is given to} *)

let long_header_flags = [ "--header"; "--proxy-header" ]

(* The options of [curl] that can stand in front of the [H] in one word, as in [-sSH]: they take
   no value. *)
let takes_no_value = function
  | '0' .. '4' | '6' | 'a' | 'B' | 'f' | 'g' | 'G' | 'i' | 'I' | 'j' | 'J' | 'k' | 'l' | 'L' | 'M'
  | 'n' | 'N' | 'O' | 'p' | 'q' | 'R' | 's' | 'S' | 'v' | 'V' | 'Z' | '#' -> true
  | _ -> false
;;

(* The same option parser reads an argv and the shell words of a command. In
   particular [-u] does not give a password to docker or sudo. An unknown
   option may take the next word, so do not guess what follows it. *)
module Curl_login = struct
  type position = Program | Options | Consume | Login | Outside

  let userinfo word from =
    match String.index_from_opt word from ':' with
    | Some i when i + 1 < String.length word -> Some (i + 1)
    | Some _ | None -> None
  ;;

  let option word =
    let len = String.length word in
    let next position = position, None in
    match word with
    | "--" -> next Outside
    | "--user" | "--proxy-user" -> next Login
    | "--header" | "--proxy-header" | "--url" | "--request" | "--user-agent" | "--data" ->
      next Consume
    | "--fail" | "--location" | "--show-error" | "--silent" | "--verbose" -> next Options
    | _ when len < 2 || not (Char.equal word.[0] '-') -> next Options
    | _ when Char.equal word.[1] '-' ->
      (match String.index_opt word '=' with
       | None -> next Outside
       | Some i ->
         (match String.sub word 0 i with
          | "--user" | "--proxy-user" -> Options, userinfo word (i + 1)
          | _ -> next Options))
    | _ ->
      let i = skip_while word takes_no_value 1 in
      if i = len then next Options
      else (
        match word.[i] with
        | 'u' | 'U' when i + 1 = len -> next Login
        | 'u' | 'U' -> Options, userinfo word (i + 1)
        | 'H' | 'X' | 'A' | 'd' -> next (if i + 1 = len then Consume else Options)
        | _ -> next Outside)
  ;;

  let is_curl word = Filename.basename word = "curl"

  let read position word =
    match position with
    | Program -> (if is_curl word then Options else Outside), None
    | Outside -> Outside, None
    | Consume -> Options, None
    | Login -> Options, userinfo word 0
    | Options -> option word
  ;;

  let mask_word position word =
    let next, password = read position word in
    let shown =
      match password with
      | None -> word
      | Some first -> String.sub word 0 first ^ mask
    in
    next, shown
  ;;

  (* Keep quotes and all instructions. A password with an expansion or
     unmatched source bytes has no single literal extent to remove. *)
  let literal text (word : shell_word) from =
    let last = word.source_past - 1 in
    let past = if last >= 0 && is_quote_sign text.[last] then last else last + 1 in
    let length = String.length word.value - from in
    let first = past - length in
    let has_code = function
      | '$' | '`' | '\\' | '\'' | '"' | '{' | '}' | '\n' | '\r' -> true
      | _ -> false
    in
    if first > word.source_at && Char.equal text.[first - 1] ':'
       && String.sub text first length = String.sub word.value from length
       && not (Prose_text_mask.holds text first ~stop:past has_code)
    then Some (first, past)
    else None
  ;;

  let spans ~in_prose text marks =
    let rec scan position spans = function
      | [] -> List.rev spans
      | (Sep | Newline | LParen | RParen) :: rest -> scan Program spans rest
      | Redir :: Word _ :: rest -> scan position spans rest
      | Redir :: rest -> scan Outside spans rest
      | Word word :: rest ->
        let position = if in_prose && position = Outside then Program else position in
        if position = Program && (word.starts_with_assign || opens_shell_command word.value)
        then scan Program spans rest
        else if word.source_past > marks.read_to && not in_prose then scan Outside spans rest
        else (
          let position, from = read position word.value in
          let range = Option.bind from (literal text word) in
          scan position (Option.fold ~none:spans ~some:(fun s -> s :: spans) range) rest)
    in
    let tokens = tokenize_shell text marks in
    let names = ref Names.empty in
    collect_tokens tokens names;
    if Names.mem "curl" !names || Names.mem "alias" !names then [] else scan Program [] tokens
  ;;
end

let redact_http_arguments = function
  | program :: args when Curl_login.is_curl program ->
    program :: snd (List.fold_left_map Curl_login.mask_word Curl_login.Options args)
  | argv -> argv
;;

let redact_http_login =
  let curl = Re.(compile (str "curl")) in
  fun ~in_prose text ->
    if String.contains text ':' && String.contains text '-' && Re.execp curl text
    then (
      let marks = read_marks text ~guesses:false in
      match Curl_login.spans ~in_prose text marks with
      | [] -> text
      | spans -> Prose_text_mask.cover text spans)
    else text
;;

let header_flag_past word =
  let is_long flag = String.equal word flag || String.starts_with ~prefix:(flag ^ "=") word in
  match List.find_opt is_long long_header_flags with
  | Some flag -> Some (String.length flag)
  | None ->
    let past = skip_while word takes_no_value 1 in
    if starts_at word 0 "-" && starts_at word past "H" then Some (past + 1) else None
;;

let is_header_flag word =
  match header_flag_past word with
  | Some past -> past = String.length word
  | None -> false
;;

let start_of_quotes text name =
  let first = back_while text is_quote_sign name in
  if starts_at text (first - 1) "$" then first - 1 else first
;;

(* Whether the word of the header, or what follows the [=] of a flag, is what [-H] is given. *)
let is_behind_a_header_flag reading name =
  let text = reading.text in
  let past = fst (before_unquoted_spaces reading (start_of_quotes text name)) in
  let past = if starts_at text (past - 1) "=" then past - 1 else past in
  let { word_from; _ } = word_at reading past in
  is_header_flag (String.sub text word_from (past - word_from))
;;

(* {1 Where the value of a header stands} *)

type place =
  | Text of int
  | Next_word of { can_run : bool }
  | Glued
  | Prose of int

let line_past reading i = (Lazy.force reading.line_ends).(i)

(* Whether a shell that starts a command at [i] runs no value: [Basic x] runs the scheme, and
   [sid=x] nothing. *)
let runs_no_value reading i =
  let text = reading.text in
  let is_field_char c = Char.equal c '.' || is_name_char c in
  let field_past = skip_while text is_field_char i in
  let scheme_past = skip_while text is_name_char i in
  let next = skip_while text is_space scheme_past in
  (field_past > i && starts_at text field_past "=")
  || (next > scheme_past
      && next < String.length text
      && is_a_scheme (String.sub text i (scheme_past - i)))
;;

(* Whether the word at [i] is in a command that runs none of its words, or in the first word of a
   command. Not in a text that gives a name a meaning of its own: [echo() { "$2"; }]. *)
let is_said reading i =
  let { command; has_code_sign; _ } = word_at reading i in
  (match command with
   | Says -> true
   | First_word -> not has_code_sign
   | Second_word | Runs | Not_known -> false)
  && defines_no_name reading
;;

(* Whether no shell runs the text in quotes at [value], also when it is the next word behind the
   name. *)
let is_no_program reading ~name ~value =
  let text = reading.text in
  let quotes = if starts_at text value "$" then value + 1 else value in
  runs_no_value reading (skip_quote_signs text quotes)
  || is_said reading name
;;

(* A header that starts a line, an entry of a list or a line of a patch. A carriage return is a
   letter to a shell. Its flag can be in front of it, as in [--header=Cookie: a]. *)
let starts_a_line text name ~is_argument =
  let line_starts_at i = i = 0 || (Char.equal text.[i - 1] '\n' && not (is_escaped text (i - 1))) in
  let back = back_while text is_space in
  let is_set = starts_at text (name - 1) "=" in
  let flag_past = if is_set then name - 1 else if is_argument then back name else name in
  let flag = back_while text is_name_char flag_past in
  let first =
    back (if is_header_flag (String.sub text flag (flag_past - flag)) then flag else name)
  in
  line_starts_at first
  || (match text.[first - 1] with
      | '-' | '+' | '*' | '#' | '^' -> line_starts_at (back (first - 1))
      | _ -> false)
;;

(* [http.extraHeader=Authorization: Basic a], as one argument or as a line. *)
let is_a_setting reading ~name ~value =
  let text = reading.text in
  let is_setting_char = function
    | '.' | ':' | '/' | '*' | '@' -> true
    | c -> is_name_char c
  in
  starts_at text (name - 1) "="
  && runs_no_value reading value
  &&
  let first = back_while text is_setting_char (name - 1) in
  first < name - 1 && (first = 0 || Char.equal text.[first - 1] '\n')
;;

let rec starts_a_word reading name =
  let text = reading.text in
  let past, spaced = before_unquoted_spaces reading name in
  past = 0
  ||
  match text.[past - 1] with
  | '\\' | '<' | '>' -> false
  | '|' | '&' -> spaced && not (ends_a_redirect text past)
  | '=' when not spaced ->
    (* [--header=Cookie:x] *)
    let flag = back_while text is_name_char (past - 1) in
    starts_at text flag "-" && starts_a_word reading flag
  | _ -> spaced
;;

(* Behind the letters of [f"x"], which a program knows and a shell does not. *)
let past_sign_letters text i =
  Prose_text_mask.opening_sign text i ~stop:(String.length text)
  |> Option.fold ~none:i ~some:fst
;;

(* The value in [{'Cookie': 'a=b; c=d'}] ends with its quotes. In [sudo -p 'Cookie': 'run'] a
   program stands there. *)
let pair_past reading { first; past; _ } ~name ~value =
  let value = past_sign_letters reading.text value in
  match quoted_at reading (value + 1) with
  | Some quoted
    when first = name
         && past <= value
         && quoted.first = value + 1
         && is_no_program reading ~name ~value -> Some quoted.past
  | Some _ | None -> None
;;

(* [Cookie:sid=x] as all of a text. *)
let is_one_word text ~value =
  (not (is_space text.[value - 1]))
  && (not (List.exists (starts_at text value) [ "\""; "'"; "`" ]))
  && not (String.exists (fun c -> is_space c || is_line_end c) text)
;;

(* No host or image has a name like [X-Api-Key] or [Cookie]: [http h X-Api-Key:ab/c]. But
   [curl Cookie:x@h.test/run] has a user of this name, [Cookie:$x] can be any word, and
   [Cookie::get] is a function in a program. *)
let is_a_header_word text ~name ~value ~past =
  let word = String.sub text name (value - name) in
  let lower = String.lowercase_ascii word in
  let can_be_another = function
    | '@' | '$' -> true
    | _ -> false
  in
  ((not (String.equal lower word)) || starts_at lower 0 "x-")
  && not
       (names_a_file text value
        || starts_at text value ":"
        || Prose_text_mask.holds text value ~stop:past can_be_another)
;;

(* A header that is one word can be something else: [docker run cookie:v2]. Behind [-H] it is
   one. A flag in front can have taken the [-H], as in [curl -A -H Cookie:x@h.test/run], so the
   value ends in front of what can be a host. *)
let place_in_a_word reading ~name ~value ~past =
  let text = reading.text in
  if not (is_behind_a_header_flag reading name || is_a_header_word text ~name ~value ~past)
  then Glued
  else if start_of_quotes text name > (word_at reading name).word_from then Text past
  else (
    let is_no_host c = not (Char.equal c '@' || is_space c || is_line_end c) in
    let host = skip_while text is_no_host value in
    Text (if starts_at text host "@" then min past host else past))
;;

(* Whether the text gives the word there a meaning of its own, so that what is behind it can
   run. *)
let is_own { text; own_names; _ } ~first ~past =
  let word = without_quote_signs (String.sub text first (past - first)) in
  Names.mem (String.trim word) (Lazy.force own_names)
;;

let is_own_scheme reading i = is_own reading ~first:i ~past:(skip_while reading.text is_name_char i)

(* The place of a value behind a name that is in a command. *)
let place_in_a_command reading ~name ~value =
  let text = reading.text in
  let is_glued = not (is_space text.[value - 1]) in
  let starts = starts_a_word reading name in
  let rest_past = if starts && is_glued then Some (word_past reading value) else None in
  if Option.is_none rest_past && not (follows_a_text reading name) then None
  else (
    match rest_past with
    | Some past when not (String.exists is_space (String.sub text value (past - value))) ->
      Some (place_in_a_word reading ~name ~value ~past)
    | Some past when starts_at text value "\\ " ->
      (* [-H Cookie:\ sid=x] *)
      if is_behind_a_header_flag reading name then Some (Text past) else None
    | Some _ | None ->
      if List.exists (starts_at text value) [ "\""; "'"; "$\""; "$'" ]
         && (is_glued || is_no_program reading ~name ~value)
      then Some (Text (fst (part_past reading value)))
      else if starts
      then (
        let can_run = not (is_said reading name) in
        (* [function Token { "$@"; }; flock Authorization: Token run] *)
        if can_run && is_own_scheme reading (skip_quote_signs reading.text value)
        then None
        else Some (Next_word { can_run }))
      else None)
;;

let value_place reading ~name ~value =
  let rec read reading ~name ~value ~is_argument ~is_guess ~depth =
    let is_guess = is_guess || not (knows reading name) in
    let reading = known_or_guessed reading name in
    let text = reading.text in
    if is_own reading ~first:name ~past:value then None
    else (
      match quoted_at reading name with
      | Some _ when depth = 0 -> None
      | Some part ->
        (match pair_past reading part ~name ~value with
         | Some past -> Some (Text past)
         | None -> read_inner reading (text_around reading part) ~name ~value ~is_guess ~depth)
      | None when value >= String.length text -> None
      | None when starts_a_line text name ~is_argument || is_a_setting reading ~name ~value ->
        Some (Text (line_past reading value))
      (* [printf 'a\nCookie: b']. For a shell that runs the text, the [\n] is a letter. *)
      | None when Prose_text_mask.is_behind_a_line_end text name ->
        Some (if is_no_program reading ~name ~value then Text (line_past reading value) else Glued)
      | None ->
        (match Hashtbl.find_opt reading.marks.tick_ends name with
         (* In [`Cookie: a`] a shell runs [Cookie:]. *)
         | Some tick -> Some (Text (min tick (line_past reading value)))
         | None -> place_in_a_command reading ~name ~value))
  and read_inner reading joined ~name ~value ~is_guess ~depth =
    let inner = Lazy.force joined.inner in
    let around = place_around joined in
    let inner_name = place_inside joined name in
    let inner_value = place_inside joined value in
    (* Not in [sudo -p 'Cookie': run]. *)
    let is_in_the_word =
      inner_value < String.length inner.text || not (is_space reading.text.[value - 1])
    in
    if joined.is_argument
       && inner_name = 0
       && is_in_the_word
       && is_one_word inner.text ~value:inner_value
    then Some (place_in_a_word reading ~name ~value ~past:(around (String.length inner.text)))
    else (
      match
        read
          inner
          ~name:inner_name
          ~value:inner_value
          ~is_argument:joined.is_argument
          ~is_guess
          ~depth:(depth - 1)
      with
      | Some (Text stop) -> Some (Text (around stop))
      | Some (Prose stop) -> Some (Prose (around stop))
      | Some (Next_word { can_run = false } | Glued) as place -> place
      | (Some (Next_word { can_run = true }) | None) as place ->
        (match Lazy.force inner.broken_from with
         | Some from when inner_name >= from && not (joined.is_argument || is_guess) ->
           Some (Prose (around (line_past inner inner_value)))
         | Some _ | None -> place))
  in
  read reading ~name ~value ~is_argument:false ~is_guess:false ~depth:deepest_text
;;

(* {1 The places of all headers} *)

let value_places reading =
  List.map (fun (name, value) -> value_place reading ~name ~value)
;;

type token_place =
  | Given
  | Can_run

let token_place reading i =
  let rec read reading i ~is_guess ~depth =
    let is_guess = is_guess || not (knows reading i) in
    let reading = known_or_guessed reading i in
    if i >= String.length reading.text || is_own_scheme reading i then None
    else (
      match quoted_at reading i with
      | Some _ when depth = 0 -> None
      | Some part ->
        let joined = text_around reading part in
        let sign = i - 1 in
        let letters = back_while reading.text (String.contains Prose_text_mask.sign_letters) sign in
        (* [f"Bearer x"] *)
        let i =
          if part.first = i && past_sign_letters reading.text letters = sign then letters else i
        in
        read (Lazy.force joined.inner) (place_inside joined i) ~is_guess ~depth:(depth - 1)
      | None when not (follows_a_text reading i) -> None
      | None ->
        let past = fst (before_unquoted_spaces reading i) in
        let given = Some (if is_guess then Can_run else Given) in
        if past = 0 || Char.equal reading.text.[past - 1] '\n' then given
        else if starts_a_command reading i then None
        else if (not (is_space reading.text.[i - 1])) || is_said reading i then given
        else Some Can_run)
  in
  read reading i ~is_guess:false ~depth:deepest_text
;;

(* {1 The mask of a command} *)

(* The value in the [name: value] whose [:] is at [i], when the name is one of a
   secret. In [{"password":"x"}] name and value are one word, and it is no program.
   With a space between them the value can be one. *)
let mapping text ~cut ~reading i =
  let len = String.length text in
  let closing_stop = back_while text is_space i in
  let name_stop = back_quote_signs text closing_stop in
  let has_closing = name_stop < closing_stop in
  let start = name_start text ~first:(max 0 (name_stop - longest_name)) name_stop in
  if start = name_stop || (closing_stop < i && not has_closing) then None
  else (
    let behind_break = is_written_break text (start - 1) in
    let start = if behind_break then start + 1 else start in
    let name = String.sub text start (name_stop - start) in
    let rec skip_spaces i = if i < len && is_space text.[i] then skip_spaces (i + 1) else i in
    let from = skip_spaces (i + 1) in
    let is_one_word = from = i + 1 in
    if (not (is_assigned_a_secret name))
       (* [docker run token:v1] *)
       || (is_one_word && not has_closing)
       (* {!Approval_text_mask} and [redact_text] read a header. *)
       || ((not has_closing) && Secret_patterns.is_sensitive_header_name name)
    then None
    else (
      let reading = Lazy.force reading in
      let around =
        match quoted_at reading from with
        | Some { opener = Quote Double; _ } -> "\""
        | Some { opener = Quote Single; _ } -> "'"
        | Some { opener = Quote Escaping | Here _; _ } | None -> ""
      in
      match mapped_value reading ~cut ~around from with
      | None -> None
      | Some { value; in_mapping } ->
        let start = back_while text (fun c -> is_name_char c || Char.equal c '.') start in
        let opening = back_quote_signs text start in
        if is_one_word
           || in_mapping
           || (behind_break && names_a_line reading ~start)
           || names_a_text
                reading
                ~start
                ~before:(String.sub text opening (start - opening))
                ~after:(String.sub text name_stop (closing_stop - name_stop))
        then Some value
        else None))
;;

let mask_flags_and_assignments ~cut text =
  let reading = lazy (read_quotes text) in
  let len = String.length text in
  let first_quote =
    let rec find i =
      if i < len && not (Char.equal text.[i] '"' || Char.equal text.[i] '\'') then find (i + 1) else i
    in
    find 0
  in
  let out = Buffer.create len in
  let copy first past = Buffer.add_substring out text first (past - first) in
  let rec loop i =
    if i < len
    then (
      match value_at text ~first_quote i with
      | None ->
        let mapped =
          if Char.equal text.[i] ':'
          then mapping text ~cut ~reading i
          else None
        in
        (match mapped with
         | Some (first, last) ->
           copy i first;
           Buffer.add_string out (masked text ~first ~last);
           loop last
         | None ->
           Buffer.add_char out text.[i];
           loop (i + 1))
      | Some { from; divider } ->
        copy i from;
        if names_a_file text from
        then loop from
        else (
          let stop = word_end text ~divider from in
          (match covered text ~cut ~from ~stop with
           | Some (first, last) ->
             copy from first;
             Buffer.add_string out (masked text ~first ~last);
             copy last stop
           | None -> copy from stop);
          loop stop))
  in
  loop 0;
  Buffer.contents out
;;

(* A string under a command key and a command refused before execution
   carry the same shell words. In argv the caller has split them already. *)
let mask_command ~cut text =
  redact_http_login ~in_prose:false text |> mask_flags_and_assignments ~cut
;;

let redact_command = mask_command ~cut:false

(* An argument is one word already, and a quote sign in it is a character. What is in
   it may still be read as code ([ssh host deploy --password 'a; run']), so it is
   masked under the other conditions. *)
let redact_argument_value value =
  let stop = word_end value ~divider:None 0 in
  if stop < String.length value || names_a_file value 0 then value
  else (
    match covered value ~cut:true ~from:0 ~stop with
    | Some _ -> masked value ~first:0 ~last:stop
    | None -> value)
;;

let redact_argument ~cut arg =
  match String.index_opt arg '=' with
  | Some i when is_secret_flag (String.sub arg 0 i) ->
    String.sub arg 0 (i + 1)
    ^ redact_argument_value (String.sub arg (i + 1) (String.length arg - i - 1))
  | Some _ | None -> mask_flags_and_assignments ~cut arg
;;

let command_keys = [ "argv"; "command"; "cmd"; "args" ]
let command_key_suffixes = [ "_command"; "-command"; "_cmd"; "-cmd" ]

let names_command key =
  let key = String.lowercase_ascii (String.trim key) in
  List.exists (String.equal key) command_keys
  || List.exists (fun suffix -> String.ends_with ~suffix key) command_key_suffixes
;;

let mask_values ~names_secret json =
  let rec mask ~under_secret = function
    | `Assoc fields ->
      `Assoc
        (List.map
           (fun (key, value) ->
              let mask = mask ~under_secret:(under_secret || names_secret key) in
              (* Only a text, alone or in a list, is what runs. *)
              let mask_argument = function
                | `String _ as text -> text
                | other -> mask other
              in
              ( key
              , match names_command key, value with
                | true, `List arguments -> `List (List.map mask_argument arguments)
                | true, value -> mask_argument value
                | false, value -> mask value ))
           fields)
    | `List items -> `List (List.map (mask ~under_secret) items)
    | (`String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null) as leaf ->
      if under_secret then `String "[REDACTED]" else leaf
  in
  mask ~under_secret:false json
;;

(* Of a tree that is [cut] off, only the last text is. *)
let map_last ~cut f items =
  let last = List.length items - 1 in
  List.mapi (fun i item -> f ~cut:(cut && i = last) item) items
;;

let rec mask_tree ~cut = function
  | `Assoc fields -> `Assoc (map_last ~cut mask_field fields)
  | `List items -> `List (map_last ~cut mask_tree items)
  | (`String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _) as json -> json

and mask_field ~cut (key, value) =
  let value =
    match names_command key, value with
    | true, `String command -> `String (mask_command ~cut command)
    | true, `List arguments -> `List (mask_arguments ~cut arguments)
    | true, (`Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _) | false, _ ->
      mask_tree ~cut value
  in
  key, value

and mask_arguments ~cut arguments =
  let after_flag = ref false in
  let position = ref Curl_login.Program in
  map_last
    ~cut
    (fun ~cut argument ->
       let is_value = !after_flag in
       after_flag := false;
       match argument with
       | `String arg ->
         after_flag := is_secret_flag arg;
         let next, arg = Curl_login.mask_word !position arg in
         position := next;
         `String
           (if is_value && not (String.starts_with ~prefix:"-" arg)
            then redact_argument_value arg
            else redact_argument ~cut arg)
       | (`Assoc _ | `List _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _) as other ->
         position := Curl_login.Outside;
         mask_tree ~cut other)
    arguments
;;

let redact_json json = mask_tree ~cut:false json

(* [redact_text] on each string. A private key can have its lines in more than one
   string. [redact_text] on the printed text hides all from the first line to the
   last, and finds no first line once that string is masked. So all that is printed
   behind an open key block is masked here, up to the line that ends the block. *)
let mask_strings ~redact_text json =
  let outside text = Secret_patterns.has_unclosed_pem_block text, redact_text text in
  let on_text in_key text =
    if not in_key
    then outside text
    else (
      match Secret_patterns.find_pem_footer_end text with
      | None -> true, mask
      | Some past ->
        let in_key, behind = outside (String.sub text past (String.length text - past)) in
        in_key, mask ^ behind)
  in
  let on_name in_key name =
    if in_key || Secret_patterns.has_unclosed_pem_block name
    then on_text in_key name
    else false, name
  in
  let rec on_json in_key = function
    | `String text ->
      let in_key, text = on_text in_key text in
      in_key, `String text
    | `Assoc fields ->
      let in_key, fields =
        List.fold_left_map
          (fun in_key (name, value) ->
             let in_key, name = on_name in_key name in
             let in_key, value = on_json in_key value in
             in_key, (name, value))
          in_key
          fields
      in
      in_key, `Assoc fields
    | `List items ->
      let in_key, items = List.fold_left_map on_json in_key items in
      in_key, `List items
    | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _) as json ->
      in_key, if in_key then `String mask else json
  in
  snd (on_json false json)
;;

(* JSON that was cut off, as [(json, added)]: [added] is what closes it. Of the
   cut text an escape or a number that is not written to its end is dropped. *)
let close_cut_json text =
  let length = String.length text in
  let rec scan i in_string closers =
    if i >= length then length, in_string, closers
    else if in_string
    then (
      match text.[i] with
      | '"' -> scan (i + 1) false closers
      | '\\' ->
        let past = if i + 1 < length && text.[i + 1] = 'u' then i + 6 else i + 2 in
        if past > length then i, true, closers else scan past true closers
      | _ -> scan (i + 1) true closers)
    else (
      match text.[i], closers with
      | '"', _ -> scan (i + 1) true closers
      | '{', _ -> scan (i + 1) false ("}" :: closers)
      | '[', _ -> scan (i + 1) false ("]" :: closers)
      | ('}' | ']'), _ :: rest -> scan (i + 1) false rest
      | _ -> scan (i + 1) false closers)
  in
  let kept, in_string, closers = scan 0 false [] in
  let rec before_literal i =
    if i = 0
    then 0
    else (
      match text.[i - 1] with
      | 'a' .. 'z' | '0' .. '9' | '-' | '+' | '.' | 'E' | 'N' | 'I' ->
        before_literal (i - 1)
      | _ -> i)
  in
  let kept = String.sub text 0 (if in_string then kept else before_literal kept) in
  let ends = if in_string then [ "\""; "\":null" ] else [ ""; "null"; ":null"; "\"\":null" ] in
  List.find_map
    (fun first ->
       let added = first ^ String.concat "" closers in
       match Yojson.Safe.from_string (kept ^ added) with
       | json -> Some (json, added)
       | exception Yojson.Json_error _ -> None)
    ends
;;

(* Yojson reads a NaN and an infinity but raises when it has to print one. An
   [`Intlit] it prints as it is spelled. *)
let rec spell_non_finite = function
  | `Float value when Float.is_nan value -> `Intlit "NaN"
  | `Float value when not (Float.is_finite value) ->
    `Intlit (if value > 0. then "Infinity" else "-Infinity")
  | `Assoc fields ->
    `Assoc (List.map (fun (name, value) -> name, spell_non_finite value) fields)
  | `List items -> `List (List.map spell_non_finite items)
  | (`String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _) as json -> json
;;

let mask_private_keys = Re.replace_string Secret_patterns.pem_private_key_re ~by:mask

(* What [redact_text] hides comes first, and the secrets of a command are masked in
   what it leaves. The other way round, a mask can take the name of a header, and
   with it all that [redact_text] hides behind that name: printed arguments are one
   line, and it goes on to the end of the line. What is left is then cut off like a
   call that was. *)
let redact_printed_arguments ~redact_text text =
  let parse text =
    (match Yojson.Safe.from_string text with
     | json -> Some (json, "")
     | exception Yojson.Json_error _ -> close_cut_json text)
    |> Option.map (fun (json, added) -> spell_non_finite json, added)
  in
  let print json ~added =
    let printed = Yojson.Safe.to_string json in
    if String.ends_with ~suffix:added printed
    then String.sub printed 0 (String.length printed - String.length added)
    else printed
  in
  let hidden = redact_text text in
  let one_line =
    match parse text with
    | None -> hidden
    | Some (json, added) ->
      (* A private key from one string to the next takes the brackets between them, and
         a header the end of one of several lines, so [hidden] can be no JSON. With the
         keys masked in each string and all on one line, [redact_text] leaves JSON. The
         masks do not start from the text itself: a mask that takes a header name would
         bring back what [redact_text] hides behind it. *)
      mask_strings ~redact_text:mask_private_keys json |> print ~added |> redact_text
  in
  match parse one_line with
  | None -> redact_http_login ~in_prose:false one_line
  | Some (json, added) ->
    (* A quote that closes the JSON says that a text of it is cut off. *)
    let cut = String.starts_with ~prefix:"\"" added in
    let masked = mask_strings ~redact_text json |> mask_tree ~cut in
    let hides_all (json, _) = Yojson.Safe.equal json masked in
    if Option.fold ~none:false ~some:hides_all (parse hidden)
    then hidden
    else redact_text (print masked ~added)
;;
