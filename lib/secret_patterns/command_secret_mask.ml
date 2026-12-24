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

(* The part of the word from [from] to [stop] that a mask covers, if one does.
   The word holds no space and no shell sign. A quote that opens in it and does
   not close says that the value goes on behind one, and a [\] at the end says
   the same: such a value is shown. *)
let covered text ~from ~stop =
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
    if is_whole
       && (not goes_on)
       && not (String.exists is_more_than_a_value core)
    then Some (first, last)
    else None)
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

(* A text with its quotes read. *)
type reading =
  { text : string
  ; quoted_from : int array (* where the quoted text around each character starts, or -1 *)
  ; inside : (int, reading) Hashtbl.t (* the quoted texts read again, by their start *)
  }

let is_quoted { quoted_from; _ } i = i >= 0 && i < Array.length quoted_from && quoted_from.(i) >= 0

(* A [$(], a [${] or a backtick in double quotes and a [<<] have quotes of their
   own, so the reading ends there, and what is behind counts as not quoted. [signs]
   is the text to read the quotes in, as long as [text]. *)
let read_quotes ?signs text =
  let signs = Option.value signs ~default:text in
  let len = String.length signs in
  let quoted_from = Array.make len (-1) in
  let quoted i ~first = if i < len then quoted_from.(i) <- first in
  let starts_word i =
    i = 0
    ||
    let before = signs.[i - 1] in
    (is_space before || is_line_end before || is_shell_sign before)
    && not (is_escaped signs (i - 1))
  in
  let rec outside i =
    if i < len
    then (
      match signs.[i] with
      | '\\' -> outside (i + 2)
      | '"' -> double (i + 1) ~first:(i + 1)
      | '\'' -> single (i + 1) ~first:(i + 1) ~escapes:(starts_at signs (i - 1) "$")
      | '#' when starts_word i -> comment i
      | '<' when starts_at signs i "<<<" -> outside (i + 3)
      | '<' when starts_at signs i "<<" -> ()
      | _ -> outside (i + 1))
  and comment i = if i < len then if is_line_end signs.[i] then outside i else comment (i + 1)
  and double i ~first =
    if i < len
    then (
      match signs.[i] with
      | '"' -> outside (i + 1)
      | '`' -> ()
      | '$' when starts_at signs i "$(" || starts_at signs i "${" -> ()
      | '\\' ->
        quoted i ~first;
        quoted (i + 1) ~first;
        double (i + 2) ~first
      | _ ->
        quoted i ~first;
        double (i + 1) ~first)
  and single i ~first ~escapes =
    if i < len
    then (
      match signs.[i] with
      | '\'' -> outside (i + 1)
      | '\\' when escapes ->
        quoted i ~first;
        quoted (i + 1) ~first;
        single (i + 2) ~first ~escapes
      | _ ->
        quoted i ~first;
        single (i + 1) ~first ~escapes)
  in
  outside 0;
  { text; quoted_from; inside = Hashtbl.create 1 }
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
  ; in_mapping : bool (* a [,], a [}] or a [\]] behind it: no program has such a name *)
  }

(* The value at [from], when it is one word and all of it. *)
let mapped_value text from =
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
  let last = if is_quoted then stop else max first (back_while text ends_an_entry stop) in
  let behind = skip_quote_signs text stop in
  let ends_entry = last < stop in
  let is_all =
    ends_entry
    || behind = len
    ||
    match text.[behind] with
    | '(' -> false
    | '\\' -> is_written_break text behind
    | c -> is_space c || is_line_end c || is_shell_sign c || ends_an_entry c
  in
  let is_shown =
    last = first
    || names_a_file text first
    || String.exists is_more_than_a_value (String.sub text first (last - first))
    ||
    match text.[first] with
    | '[' | '{' -> true
    | '-' | '.' | '%' -> not is_quoted
    | _ -> false
  in
  if starts_at text stop sign && is_all && not is_shown
  then
    Some
      { value = first, last
      ; in_mapping = ends_entry || (behind < len && ends_an_entry text.[behind])
      }
  else None
;;

let is_word_char c = not (is_space c || is_line_end c || is_shell_sign c)

(* Where the word that goes on at [i], outside of quotes, starts. *)
let rec word_start reading i =
  let text = reading.text in
  if starts_at text (i - 2) "\\\n" then word_start reading (i - 2)
  else if i > 0 && (is_word_char text.[i - 1] || is_quoted reading (i - 1) || is_escaped text (i - 1))
  then word_start reading (i - 1)
  else i
;;

(* Whether the word has a quoted part before [i]. A shell that reads the word
   again sees the parts as one text: [bash -c "sudo "-p" password: run"]. *)
let is_glued reading i =
  let start = word_start reading i in
  String.exists (function '"' | '\'' -> true | _ -> false) (String.sub reading.text start (i - start))
;;

(* The innermost quoted text around [i], and where [i] is in it; none if the text
   is only a part of its word. A shell can read that text again, as [bash -c] and
   [ssh] do, and a quote sign behind a [\] is a sign there. *)
let rec innermost reading i =
  if not (is_quoted reading i) then Some (reading, i)
  else (
    let first = reading.quoted_from.(i) in
    if is_glued reading (first - 1) then None
    else (
      let inner =
        match Hashtbl.find_opt reading.inside first with
        | Some inner -> inner
        | None ->
          let len = String.length reading.text in
          let rec past i = if i < len && reading.quoted_from.(i) = first then past (i + 1) else i in
          let text = String.sub reading.text first (past i - first) in
          let signs = Bytes.of_string text in
          String.iteri
            (fun i c ->
               if i > 0 && Char.equal c '"' && Char.equal (Bytes.get signs (i - 1)) '\\'
               then (
                 Bytes.set signs (i - 1) '"';
                 Bytes.set signs i '_'))
            text;
          let inner = read_quotes ~signs:(Bytes.to_string signs) text in
          Hashtbl.add reading.inside first inner;
          inner
      in
      innermost inner (i - first)))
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

(* Whether the word behind the one at [i], which is not quoted, is a value there
   and no program. In [sudo -p password: run], [> password: run] and
   [A=password: run] it is what runs, and in [if token: run] it is code. *)
let rec follows_a_text reading i =
  let text = reading.text in
  let rec before_spaces i ~spaced =
    if starts_at text (i - 2) "\\\n" then before_spaces (i - 2) ~spaced
    else if i > 0
            && is_space text.[i - 1]
            && not (is_quoted reading (i - 1) || is_escaped text (i - 1))
    then before_spaces (i - 1) ~spaced:true
    else i, spaced
  in
  let is_redirect past =
    past > 0
    &&
    match text.[past - 1] with
    | '<' | '>' -> true
    | '-' -> starts_at text (past - 3) "<<-"
    | '|' | '&' -> starts_at text (past - 2) ">" || starts_at text (past - 2) "<"
    | _ -> false
  in
  (* A file that a redirect names says nothing: the word in front of it is read. *)
  let rec leaves_a_text past =
    let start = word_start reading past in
    start = past
    ||
    let bare = min past (skip_quote_signs text start) in
    (not (takes_the_next_word (String.sub text bare (past - bare))))
    &&
    let before = fst (before_spaces start ~spaced:false) in
    (not (is_redirect before))
    ||
    let operator =
      back_while text (function '<' | '>' | '&' | '|' | '-' | '0' .. '9' -> true | _ -> false) before
    in
    leaves_a_text (fst (before_spaces operator ~spaced:false))
  in
  let past, spaced = before_spaces i ~spaced:false in
  past = 0
  || is_line_end text.[past - 1]
  || ((not (is_redirect past))
      &&
      if spaced then leaves_a_text past
      else (
        match text.[past - 1] with
        | ';' | '|' | '&' | '(' -> not (is_escaped text (past - 1))
        | '{' | '[' | ',' ->
          (* [{user: a,password: b}] *)
          let start = word_start reading past in
          start < i
          && (not (Char.equal text.[start] '-'))
          && (not (String.contains (String.sub text start (past - start)) '='))
          && follows_a_text reading start
        (* A [)] and a backtick can close a part of the word: [A=$(b)password: run]. *)
        | _ -> false))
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

(* Whether the name from [start], with its quote signs from [opening], can have a
   value behind a space. *)
let names_a_text reading ~opening ~start ~has_closing =
  match innermost reading opening with
  | None -> false
  | Some (reading, at) ->
    let start = at + start - opening in
    let text = reading.text in
    let line_starts_at i =
      i = 0 || (is_line_end text.[i - 1] && not (starts_at text (i - 2) "\\"))
    in
    (match has_closing, at < start with
     (* The quote sign in front of the name closes this text. *)
     | _ when start >= String.length text -> false
     | false, true -> opens_a_text reading ~opening:at ~start
     | true, false -> false
     | true, true -> follows_a_text reading at
     | false, false ->
       (* A line of a patch starts with [+] or [-]. *)
       if Char.equal text.[start] '-' then line_starts_at start
       else if start > 0 && Char.equal text.[start - 1] '+' then line_starts_at (start - 1)
       else follows_a_text reading start)
;;

(* The value in the [name: value] whose [:] is at [i], when the name is one of a
   secret. In [{"password":"x"}] name and value are one word, and it is no program.
   With a space between them the value can be one. *)
let mapping text ~reading i =
  let len = String.length text in
  let closing_stop = back_while text is_space i in
  let name_stop = back_quote_signs text closing_stop in
  let has_closing = name_stop < closing_stop in
  let start = name_start text ~first:(max 0 (name_stop - longest_name)) name_stop in
  if start = name_stop || (closing_stop < i && not has_closing) then None
  else (
    let behind_break =
      is_written_break text (start - 1) && is_quoted (Lazy.force reading) start
    in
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
      match mapped_value text from with
      | None -> None
      | Some { value; in_mapping } ->
        let start = back_while text (fun c -> is_name_char c || Char.equal c '.') start in
        let opening = back_quote_signs text start in
        if is_one_word
           || in_mapping
           || behind_break
           || names_a_text (Lazy.force reading) ~opening ~start ~has_closing
        then Some value
        else None))
;;

let redact_command text =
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
          then mapping text ~reading i
          else None
        in
        (match mapped with
         | Some (first, last) ->
           copy i first;
           Buffer.add_string out mask;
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
          (match covered text ~from ~stop with
           | Some (first, last) ->
             copy from first;
             Buffer.add_string out mask;
             copy last stop
           | None -> copy from stop);
          loop stop))
  in
  loop 0;
  Buffer.contents out
;;

(* An argument is one word already. What is in it may still be read as code
   ([ssh host deploy --password 'a; run']), so it is masked under the same
   conditions. *)
let redact_argument_value value =
  let stop = word_end value ~divider:None 0 in
  if stop < String.length value || names_a_file value 0 then value
  else (
    match covered value ~from:0 ~stop with
    | Some _ -> mask
    | None -> value)
;;

let redact_argument arg =
  match String.index_opt arg '=' with
  | Some i when is_secret_flag (String.sub arg 0 i) ->
    String.sub arg 0 (i + 1)
    ^ redact_argument_value (String.sub arg (i + 1) (String.length arg - i - 1))
  | Some _ | None -> redact_command arg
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

let rec redact_json = function
  | `Assoc fields -> `Assoc (List.map redact_field fields)
  | `List items -> `List (List.map redact_json items)
  | (`String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _) as json -> json

and redact_field (key, value) =
  let value =
    match names_command key, value with
    | true, `String command -> `String (redact_command command)
    | true, `List arguments -> `List (redact_arguments arguments)
    | true, (`Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _) | false, _ ->
      redact_json value
  in
  key, value

and redact_arguments arguments =
  let _, reversed =
    List.fold_left
      (fun (after_flag, reversed) argument ->
         match argument with
         | `String arg ->
           let shown =
             if after_flag && not (String.starts_with ~prefix:"-" arg)
             then redact_argument_value arg
             else redact_argument arg
           in
           is_secret_flag arg, `String shown :: reversed
         | (`Assoc _ | `List _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _) as other ->
           false, redact_json other :: reversed)
      (false, [])
      arguments
  in
  List.rev reversed
;;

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

(* [redact_text] masks a header to the end of its line, and printed arguments are
   one line: the text it leaves may be no JSON, with a secret in front of the
   header still in it. So each string is masked before the arguments are printed.
   It then runs on the whole text as well, so that what it hid before stays
   hidden. *)
let redact_printed_arguments ~redact_text text =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error _ -> redact_text text
  | json ->
    let strings_masked = mask_strings ~redact_text json in
    let masked = redact_json strings_masked in
    if Yojson.Safe.equal strings_masked masked
    then redact_text text
    else redact_text (Yojson.Safe.to_string masked)
;;
