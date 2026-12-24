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
  let assigned = String.lowercase_ascii name ^ "=" in
  let is_secret =
    (not (String.equal name ""))
    && (not (starts_at text (i + 1) "="))
    (* The value of an alias is a command. *)
    && (not (starts_at text (start - 6) "alias." || starts_at text (start - 6) "alias "))
    && (is_secret_name name
        || List.exists
             (fun suffix -> String.ends_with ~suffix assigned)
             Secret_patterns.sensitive_cli_assignment_markers)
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

let redact_command text =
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
        Buffer.add_char out text.[i];
        loop (i + 1)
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
