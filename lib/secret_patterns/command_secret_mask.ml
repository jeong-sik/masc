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

let is_secret_name =
  (* The longest known name has four words. *)
  let last_words words =
    let count = List.length words in
    List.filteri (fun i _ -> i >= count - 4) words
  in
  let rec any_tail = function
    | [] -> false
    | _ :: rest as words ->
      Secret_patterns.is_sensitive_key (String.concat "_" words) || any_tail rest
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

(* {1 [name: value]} *)

(* The names of {!Secret_key_name} that no assignment has. *)
let is_mapped_to_a_secret name =
  is_assigned_a_secret name
  ||
  let lower = String.lowercase_ascii name in
  List.exists
    (fun suffix -> String.ends_with ~suffix lower)
    [ "signing_key"; "signing-key"; "encryption_key"; "encryption-key" ]
;;

let rec back_while text accepts i =
  if i > 0 && accepts text.[i - 1] then back_while text accepts (i - 1) else i
;;

(* A [\] in front of the character at [i] takes its meaning away. *)
let is_escaped text i = (i - back_while text (Char.equal '\\') i) mod 2 = 1

type quote =
  | Double
  | Single
  | Escaping (* [$'x'] *)

(* The part of a word in front of a character. *)
type word =
  { word_from : int
  ; has_quote_sign : bool
  ; has_code_sign : bool (* a [=], or a space or a shell sign that is quoted *)
  }

(* A text with its quotes read. Every name in the text asks about the same words,
   so what is read of them is kept: the time stays in line with the length. *)
type reading =
  { text : string
  ; quoted_from : int array (* where the quoted text around each character starts, or -1 *)
  ; quotes : (int, quote) Hashtbl.t (* the sign of each quoted text, by its start *)
  ; read_to : int (* the quotes behind this are not known *)
  ; words : word array Lazy.t (* for each place in the text, and its end *)
  ; inside : (int, (reading * int array) option) Hashtbl.t
    (* the quoted texts as a shell gets them, by their start *)
  ; texts_followed : (int, bool) Hashtbl.t (* {!follows_a_text}, by the place *)
  ; double_ends : int array Lazy.t (* {!value_ends} for each quote sign *)
  ; single_ends : int array Lazy.t
  }

let is_quoted { quoted_from; _ } i = i >= 0 && i < Array.length quoted_from && quoted_from.(i) >= 0
let is_word_char c = not (is_space c || is_line_end c || is_shell_sign c)

(* Where the word that goes on at each place, outside of quotes, starts. *)
let read_words text ~is_quoted =
  let len = String.length text in
  let words = Array.make (len + 1) { word_from = 0; has_quote_sign = false; has_code_sign = false } in
  let is_escaped = ref false in
  for i = 1 to len do
    let c = text.[i - 1] in
    let goes_on = is_word_char c || is_quoted (i - 1) || !is_escaped in
    words.(i)
      <- (if starts_at text (i - 2) "\\\n" then words.(i - 2)
          else if goes_on
          then (
            let word = words.(i - 1) in
            { word with
              has_quote_sign = word.has_quote_sign || Char.equal c '"' || Char.equal c '\''
            ; has_code_sign = word.has_code_sign || Char.equal c '=' || not (is_word_char c)
            })
          else { word_from = i; has_quote_sign = false; has_code_sign = false });
    is_escaped := Char.equal c '\\' && not !is_escaped
  done;
  words
;;

let word_at reading i = (Lazy.force reading.words).(i)

(* For each place the next [sign], or the next character that ends a value or says that
   the text is more than one. *)
let value_ends text sign =
  let len = String.length text in
  let ends = Array.make (len + 1) len in
  for i = len - 1 downto 0 do
    let c = text.[i] in
    ends.(i)
      <- (if Char.equal c sign || not (is_word_char c) || is_more_than_a_value c
          then i
          else ends.(i + 1))
  done;
  ends
;;

(* A [$(], a [${] or a backtick in double quotes and a [<<] have quotes of their
   own, so the reading ends there, and what is behind counts as not quoted. *)
let read_quotes text =
  let len = String.length text in
  let quoted_from = Array.make len (-1) in
  let quotes = Hashtbl.create 1 in
  let quoted i ~first = if i < len then quoted_from.(i) <- first in
  let starts_word i =
    i = 0 || not (is_word_char text.[i - 1] || is_escaped text (i - 1))
  in
  let in_backticks = ref false in
  let rec outside i =
    if i >= len then len
    else (
      match text.[i] with
      | '\\' -> outside (i + 2)
      | '`' ->
        in_backticks := not !in_backticks;
        outside (i + 1)
      | '"' -> opens Double (i + 1)
      | '\'' -> opens Single (i + 1)
      | '$' when starts_at text i "$$" -> outside (i + 2)
      | '$' when starts_at text i "$'" -> opens Escaping (i + 2)
      (* [$(b)#] goes on, and a [#] behind [(b)] starts a comment, as one behind the
         first backtick of [`# b`] does. *)
      | '#' when starts_at text (i - 1) ")" -> i
      | '#' when starts_at text (i - 1) "`" -> if !in_backticks then i else outside (i + 1)
      | '#' when starts_word i -> comment i
      | '<' when starts_at text i "<<<" -> outside (i + 3)
      | '<' when starts_at text i "<<" -> i
      | _ -> outside (i + 1))
  and comment i =
    if i >= len then len else if is_line_end text.[i] then outside i else comment (i + 1)
  and opens quote first =
    Hashtbl.replace quotes first quote;
    match quote with
    | Double -> double first ~first
    | Single | Escaping -> single first ~first ~escapes:(quote = Escaping)
  and double i ~first =
    if i >= len then len
    else (
      match text.[i] with
      | '"' -> outside (i + 1)
      | '`' -> i
      | '$' when starts_at text i "$(" || starts_at text i "${" -> i
      | '\\' ->
        quoted i ~first;
        quoted (i + 1) ~first;
        double (i + 2) ~first
      | _ ->
        quoted i ~first;
        double (i + 1) ~first)
  and single i ~first ~escapes =
    if i >= len then len
    else (
      match text.[i] with
      | '\'' -> outside (i + 1)
      | '\\' when escapes ->
        quoted i ~first;
        quoted (i + 1) ~first;
        single (i + 2) ~first ~escapes
      | _ ->
        quoted i ~first;
        single (i + 1) ~first ~escapes)
  in
  let read_to = outside 0 in
  let is_quoted i = quoted_from.(i) >= 0 in
  { text
  ; quoted_from
  ; quotes
  ; read_to
  ; words = lazy (read_words text ~is_quoted)
  ; inside = Hashtbl.create 1
  ; texts_followed = Hashtbl.create 1
  ; double_ends = lazy (value_ends text '"')
  ; single_ends = lazy (value_ends text '\'')
  }
;;

(* The quoted text from [first] to [past] as a shell gives it to the command, and
   the place in it of each character. None when a [$'x'] has an escape that is not
   read here: [\x3e] is a [>]. *)
let without_quoting text quote ~first ~past =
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
      match quote, text.[i], next with
      | Double, '\\', Some '\n' -> escape None
      | Double, '\\', Some ('"' | '\\' | '$' | '`')
      | Escaping, '\\', Some ('"' | '\\' | '\'') -> escape next
      | Escaping, '\\', Some 'n' -> escape (Some '\n')
      | Escaping, '\\', Some 't' -> escape (Some '\t')
      | Escaping, '\\', _ -> None
      | (Double | Single | Escaping), c, _ ->
        Buffer.add_char out c;
        read (i + 1))
  in
  read first
;;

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

(* Whether the word has a quoted part before [i]. A shell that reads the word
   again sees the parts as one text: [bash -c "sudo "-p" password: run"]. *)
let is_glued reading i = (word_at reading i).has_quote_sign

(* The innermost quoted text around [i], and where [i] and [start], which is not
   in front of it, are in it; none if the text is only a part of its word. A shell
   can read that text again, as [bash -c] and [ssh] do. *)
let rec innermost reading i ~start =
  if not (is_quoted reading i) then Some (reading, i, start)
  else (
    let first = reading.quoted_from.(i) in
    if is_glued reading (first - 1) then None
    else (
      let inside =
        match Hashtbl.find_opt reading.inside first with
        | Some inside -> inside
        | None ->
          let len = String.length reading.text in
          let rec past i = if i < len && reading.quoted_from.(i) = first then past (i + 1) else i in
          let inside =
            without_quoting reading.text (Hashtbl.find reading.quotes first) ~first ~past:(past i)
            |> Option.map (fun (text, places) -> read_quotes text, places)
          in
          Hashtbl.add reading.inside first inside;
          inside
      in
      match inside with
      | None -> None
      | Some (inner, places) ->
        let place i = places.(min (i - first) (Array.length places - 1)) in
        innermost inner (place i) ~start:(place start)))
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

(* What a command can stand behind, when it is the first word of one itself. *)
let opens_a_command word = List.exists (String.equal word) [ "then"; "do"; "else"; "{" ]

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

let ends_a_redirect text past =
  past > 0
  &&
  match text.[past - 1] with
  | '<' | '>' -> true
  | '-' -> starts_at text (past - 3) "<<-"
  | '|' | '&' -> starts_at text (past - 2) ">" || starts_at text (past - 2) "<"
  | _ -> false
;;

(* Whether the word that ends at [past] is an option of [echo], and that [echo] is
   what runs. It takes no value for these, and prints all that is behind them. Where
   the quotes are not known, the word may be a part of another. *)
let rec is_option_of_echo reading past =
  let start = (word_at reading past).word_from in
  is_echo_option (String.sub reading.text start (past - start))
  && past <= reading.read_to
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
          (past <= reading.read_to || not (word_at reading past).has_quote_sign)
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
    let is_read = at < reading.read_to in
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

let starts_a_text reading start = names_a_text reading ~start ~before:"" ~after:""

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

(* {1 Arguments that nothing runs} *)

(* It sends what it is given, and has no option that runs a program. *)
let curl = "curl"
let curl_name = Re.(compile (seq [ bow; str curl; eow ]))
let quote_sign = Re.(compile (alt [ str "\\\n"; set "\"'\\" ]))

(* The text can say what the name runs, as [curl() { eval "$2"; }] and
   [alias c"ur"l='bash -c'] do. So it has to stand in no other place than where it is the
   first word of a command, read with the quote signs and without them. *)
let names_curl_only_as_a_command text ~calls =
  List.for_all
    (fun text -> calls = List.length (Re.all curl_name text))
    [ text; Re.replace_string quote_sign ~by:"" text ]
;;

type next_word =
  | Of_a_command (* the first one *)
  | Of_curl
  | Of_curl_redirect (* the target of [<] or [>] *)
  | Of_another

let sent_arguments text =
  let len = String.length text in
  let reading = read_quotes text in
  let goes_on i =
    i < len && (is_quoted reading i || is_word_char text.[i] || is_escaped text i)
  in
  let rec word_past i = if goes_on i then word_past (i + 1) else i in
  let rec has_unquoted_expansion i ~past =
    i < past
    && (((not (is_quoted reading i))
         && (not (is_escaped text i))
         &&
         match text.[i] with
         | '$' | '{' -> true
         | _ -> false)
        || has_unquoted_expansion (i + 1) ~past)
  in
  let rec defines_a_function i =
    if i < len && is_space text.[i] then defines_a_function (i + 1) else starts_at text i "("
  in
  let behind_sign i next =
    match text.[i], next with
    | ('\n' | ';' | '('), _ -> Of_a_command
    | ('|' | '&'), (Of_curl | Of_curl_redirect)
      when starts_at text (i - 1) ">" || starts_at text (i - 1) "<" ->
      Of_curl_redirect
    | '&', Of_curl when starts_at text i "&>" -> Of_curl_redirect
    | ('|' | '&'), _ -> Of_a_command
    | ('<' | '>'), (Of_curl | Of_curl_redirect) -> Of_curl_redirect
    | (' ' | '\t'), _ -> next
    | _, (Of_a_command | Of_curl | Of_curl_redirect | Of_another) -> Of_another
  in
  let rec read i next ~calls arguments =
    if i >= reading.read_to then calls, arguments
    else if starts_at text i "\\\n" && not (is_quoted reading i)
    then read (i + 2) next ~calls arguments
    else if not (goes_on i) then read (i + 1) (behind_sign i next) ~calls arguments
    else (
      let past = word_past i in
      let word = String.sub text i (past - i) in
      if past > reading.read_to || (past = reading.read_to && reading.read_to < len)
      then calls, arguments
      else (
        match next with
        | Of_curl_redirect -> read past Of_curl ~calls arguments
        | Of_curl ->
          let arguments =
            if has_unquoted_expansion i ~past then arguments else (i, past) :: arguments
          in
          read past next ~calls arguments
        | Of_a_command when opens_a_command word -> read past next ~calls arguments
        | Of_a_command when String.equal word curl && not (defines_a_function past) ->
          read past Of_curl ~calls:(calls + 1) arguments
        | Of_a_command | Of_another -> read past Of_another ~calls arguments))
  in
  let calls, arguments = read 0 Of_a_command ~calls:0 [] in
  if names_curl_only_as_a_command text ~calls then List.rev arguments else []
;;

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
    if (not (is_mapped_to_a_secret name))
       (* [docker run token:v1] *)
       || (is_one_word && not has_closing)
       (* {!Approval_text_mask} and [redact_text] read a header. *)
       || ((not has_closing) && Secret_patterns.is_sensitive_header_name name)
    then None
    else (
      let reading = Lazy.force reading in
      let around =
        if from < len && is_quoted reading from
        then (
          match Hashtbl.find_opt reading.quotes reading.quoted_from.(from) with
          | Some Double -> "\""
          | Some Single -> "'"
          | Some Escaping | None -> "")
        else ""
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

let mask_command ~cut text =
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
  | Some _ | None -> mask_command ~cut arg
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
  map_last
    ~cut
    (fun ~cut argument ->
       let is_value = !after_flag in
       after_flag := false;
       match argument with
       | `String arg ->
         after_flag := is_secret_flag arg;
         `String
           (if is_value && not (String.starts_with ~prefix:"-" arg)
            then redact_argument_value arg
            else redact_argument ~cut arg)
       | (`Assoc _ | `List _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _) as other ->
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
      | 'a' .. 'z' | '0' .. '9' | '-' | '+' | '.' | 'E' -> before_literal (i - 1)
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

let mask_private_keys = Re.replace_string Secret_patterns.pem_private_key_re ~by:mask

(* What [redact_text] hides comes first, and the secrets of a command are masked in
   what it leaves. The other way round, a mask can take the name of a header, and
   with it all that [redact_text] hides behind that name: printed arguments are one
   line, and it goes on to the end of the line. What is left is then cut off like a
   call that was. *)
let redact_printed_arguments ~redact_text text =
  let parse text =
    match Yojson.Safe.from_string text with
    | json -> Some (json, "")
    | exception Yojson.Json_error _ -> close_cut_json text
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
  | None -> one_line
  | Some (json, added) ->
    (* A quote that closes the JSON says that a text of it is cut off. *)
    let cut = String.starts_with ~prefix:"\"" added in
    let masked = mask_strings ~redact_text json |> mask_tree ~cut in
    let hides_all (json, _) = Yojson.Safe.equal json masked in
    if Option.fold ~none:false ~some:hides_all (parse hidden)
    then hidden
    else redact_text (print masked ~added)
;;
