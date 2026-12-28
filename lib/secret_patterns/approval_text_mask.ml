module Prose = Prose_text_mask
module Command = Command_secret_mask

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
  | ',' -> false
  | _ -> true
;;

let skip text i accepts = Prose.skip text i ~stop:(String.length text) accepts

(* The end of the quote signs at [i], as they stand around a value. *)
let rec quote_signs text i =
  let sign = skip text i (Char.equal '\\') in
  if starts_at text sign "\"" || starts_at text sign "'" then quote_signs text (sign + 1) else i
;;

(* {1 What a shell replaces} *)

(* [$(cat "$F")], [`cat t`] and [${T}]. *)
type replaced =
  | Nothing
  | Up_to of int
  | Unclear (* a sign in it can end it earlier or later *)

let replaced_at text i =
  let rec in_a_command i ~depth =
    if i >= String.length text then Unclear
    else (
      match text.[i] with
      | '\\' | '`' | '\n' | '"' | '\'' -> Unclear
      | '(' -> in_a_command (i + 1) ~depth:(depth + 1)
      | ')' -> if depth = 0 then Up_to (i + 1) else in_a_command (i + 1) ~depth:(depth - 1)
      | _ -> in_a_command (i + 1) ~depth)
  in
  let closed_by sign first ~unclear =
    let past = skip text first (fun c -> not (String.contains unclear c)) in
    if starts_at text past sign then Up_to (past + 1) else Unclear
  in
  if starts_at text i "$(" then in_a_command (i + 2) ~depth:0
  else if starts_at text i "${" then closed_by "}" (i + 2) ~unclear:"\"'\\`\n{}()"
  else if starts_at text i "`" then closed_by "`" (i + 1) ~unclear:"\"'\\`\n"
  else Nothing
;;

(* {1 One value} *)

(* The end of the characters of a value from [i] on, in front of what a shell can make a word, a
   file or a command of: [x$IFS/tmp/run], [x${IFS:0:1}/tmp/run], [x{-o,/tmp/pwn}]. A [$] in a
   password names nothing: [ab$fakepw1x]. *)
let rec run_past text i =
  let is_made_another = function
    | '{' -> true
    | '$' ->
      List.exists (starts_at text (i + 1)) [ "{"; "(" ]
      || Option.is_some (Prose.name_past text i ~stop:(String.length text))
    | _ -> false
  in
  if i < String.length text && is_value_char text.[i] && not (is_made_another text.[i])
  then run_past text (i + 1)
  else i
;;

type value =
  { first : int
  ; past : int
  ; behind : int (* the closing quote signs too *)
  }

(* The run of characters at [i], with the same quote signs on both sides. One that only names a
   value is none. *)
let value_at text i =
  let first = quote_signs text i in
  let past = run_past text first in
  let signs = String.sub text i (first - i) in
  if past > first && starts_at text past signs && Prose.holds_a_value text ~first ~past
  then Some { first; past; behind = past + String.length signs }
  else None
;;

let equals_at text i = Prose.equals_at text i ~stop:(String.length text)

(* With no quotes a blank can be written [\ ]. *)
let rec blanks_past text i =
  if starts_at text i "\\ " then blanks_past text (i + 2)
  else if i < String.length text && is_space text.[i] then blanks_past text (i + 1)
  else i
;;

(* Whether a word that can be a program is hidden all the same: it looks as if a machine made
   it, and is not the one of [docker run cookie:v2] or [scp cookie:a1b2/c .]. A [=] ends
   base64, and no path. *)
let looks_made text (first, past) =
  let names_a_place = function
    | '@' -> true
    | '/' -> not (Char.equal text.[past - 1] '=')
    | _ -> false
  in
  Prose.is_credential text ~first ~past
  && not (Prose.holds text first ~stop:past names_a_place)
;;

(* Where the credential starts: behind a scheme ([Bearer x], [Bearer: x]) or at once. A scheme
   that is not known is one when a field is behind it, or one word that is the end of the text. *)
let credential text from ~is_text =
  let len = String.length text in
  let word = skip text from is_name_char in
  let is_known = Prose.names_scheme (String.sub text from (word - from)) in
  let next = blanks_past text (if is_known && starts_at text word ":" then word + 1 else word) in
  let is_scheme () =
    is_known
    || Option.is_some (equals_at text next)
    || (is_text
        && quote_signs text (skip text next is_value_char) = len
        && not (looks_made text (from, word)))
  in
  if word > from
     && next > word
     && next < len
     && (is_value_char text.[next] || quote_signs text next > next)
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

module Names = Set.Make (String)

(* A shell reads these itself, and they say what runs. *)
let shell_variables =
  Names.of_list
    [ "PATH"; "IFS"; "ENV"; "BASH_ENV"; "PS4"; "PROMPT_COMMAND"; "LD_PRELOAD"
    ; "DYLD_INSERT_LIBRARIES"; "CDPATH"; "SHELL"
    ]
;;

(* Whether something in the text reads the variable of a name. *)
let reads_variable =
  let open Re in
  (* In printed JSON a line end is written [\\n], also the one in [$A\] and [B]. *)
  let slashes = compile (seq [ rep1 (char '\\'); opt (set "\nn") ]) in
  let of_a_name = compile (str "${!") in
  let letter = alt [ rg 'a' 'z'; rg 'A' 'Z'; char '_' ] in
  let name =
    compile
      (seq
         [ char '$'
         ; opt (char '{')
         ; opt (char '#')
         ; group (seq [ letter; rep (alt [ letter; rg '0' '9' ]) ])
         ])
  in
  fun text ->
    let text = replace_string slashes ~by:"" text in
    (* [${!A}] reads the one that [A] names. *)
    if execp of_a_name text then Fun.const true
    else (
      let names = Names.of_list (List.map (fun found -> Group.get found 1) (all name text)) in
      fun variable -> Names.mem variable shell_variables || Names.mem variable names)
;;

(* The value of the [name=value] whose [=] is at [equals]. [A=x; $A] and [A=x ./run] are no
   fields of a header: they say what runs, or what a program gets. *)
let field_value text ~name ~equals { first; past; behind } ~is_read spans =
  let next = skip text behind is_space in
  let ends_there =
    next = behind || next = String.length text || divides_fields text.[next]
  in
  if ends_there
     && (not (names_a_file text first))
     && not (is_read (String.sub text name (equals - name)))
  then (first, past) :: spans
  else spans
;;

(* The place behind the next sign that divides two fields, but not one in what a shell
   replaces. *)
let rec next_field text i =
  if i >= String.length text then i
  else (
    match replaced_at text i with
    | Up_to past -> next_field text past
    | Unclear -> String.length text
    | Nothing when divides_fields text.[i] ->
      skip text i (fun c -> divides_fields c || is_space c)
    | Nothing -> next_field text (i + 1))
;;

(* The value of each [name=value] that stands at [i] or right behind a sign that divides
   two of them: the other cookies, and the fields of a signed request. A word as long as a key
   goes there too when no blank is in front of it: a token of Laravel is [1|a7b..], and a [=]
   can end one. All else stays, for it can be what runs, and what that is given:
   [bash -c 'Cookie: x; ./deploy --to=h']. A value in quotes that is more than one run stays
   too, and a field behind a sign in it does not. *)
let rec fields text i ~is_read spans =
  if i >= String.length text then spans
  else (
    let behind, spans =
      match
        Option.bind (equals_at text i) (fun equals ->
          Option.map (fun value -> equals, value) (value_at text (equals + 1)))
      with
      | Some (equals, value) ->
        value.behind, field_value text ~name:i ~equals value ~is_read spans
      | None ->
        (match value_at text i with
         | Some { first; past; behind }
           when past - first >= Prose.key_part
                && looks_made text (first, past)
                && not (is_space text.[i - 1]) -> behind, (first, past) :: spans
         | Some _ | None -> i, spans)
    in
    fields text (next_field text behind) ~is_read spans)
;;

(* {1 The values of all headers} *)

type region =
  { header : Prose.header
  ; place : Command.place
  ; stop : int (* the value ends here at the latest *)
  }

(* No region reaches the next header, so that a text full of them takes no longer than another
   of its length. *)
let regions text reading headers =
  let region header place ~next =
    let stop =
      match place with
      | Command.Text stop | Command.Prose stop -> min stop next
      | Command.Next_word _ | Command.Glued -> next
    in
    let stop = Prose.line_past text header.Prose.value ~stop in
    if stop > header.Prose.value then Some { header; place; stop } else None
  in
  let rec read headers places =
    match headers, places with
    | header :: later, place :: places ->
      let next =
        match later with
        | { Prose.name; _ } :: _ -> name
        | [] -> String.length text
      in
      let later = read later places in
      (match Option.bind place (region header ~next) with
       | Some region -> region :: later
       | None -> later)
    | [], _ | _, [] -> []
  in
  List.map (fun { Prose.name; value; _ } -> name, value) headers
  |> Command.value_places reading
  |> read headers
;;

(* [text] is what stands from the end of the name on, and [value] the place of the value in
   it. [front] is the name, with the quote sign that is right in front of it. *)
let mask_value text ~front ~value ~place ~is_read =
  (* A credential, and the fields behind it. *)
  let mask_credential ~is_text =
    let value = Command.past_sign_letters text (blanks_past text value) in
    (* ["Basic x"] *)
    let from = if Option.is_none (value_at text value) then quote_signs text value else value in
    let start = credential text from ~is_text in
    (* [sid="a b"] *)
    let is_a_field =
      match equals_at text start with
      | None -> false
      | Some equals ->
        is_read (String.sub text start (equals - start))
        || quote_signs text (equals + 1) > equals + 1
    in
    match if is_a_field then None else value_at text start with
    | Some { first; past; behind } ->
      let is_scheme = Prose.names_scheme (String.sub text first (past - first)) in
      let spans = if is_scheme then [] else [ first, past ] in
      if is_text then fields text behind ~is_read spans else spans
    | None -> if is_text then fields text start ~is_read [] else []
  in
  match place with
  | Command.Prose _ ->
    let shift = String.length front in
    Prose.header_words (front ^ text)
    |> List.map (fun (first, past) -> first - shift, past - shift)
    |> cover text
  | Command.Text _ -> cover text (List.rev (mask_credential ~is_text:true))
  | Command.Next_word { can_run } ->
    let spans = mask_credential ~is_text:false in
    cover text (if can_run then List.filter (looks_made text) spans else spans)
  | Command.Glued ->
    (match value_at text value with
     | Some { first; past; behind = _ } when looks_made text (first, past) ->
       cover text [ first, past ]
     | Some _ | None -> text)
;;

(* {1 Keys and URLs} *)

let rec skip_breaks text i =
  if starts_at text i "\\n" then skip_breaks text (i + 2)
  else if i < String.length text && (is_space text.[i] || is_line_end text.[i])
  then skip_breaks text (i + 1)
  else i
;;

(* Whether the run can be the last line of a key, which can be short. A program between the lines
   of a key stays in view. *)
let ends_a_key text ~first ~past =
  past = first
  || Char.equal text.[past - 1] '='
  || (past - first >= Prose.key_part
      && (not (Prose.is_path text ~first ~past))
      && not (Prose.is_identifier text ~first ~past))
;;

(* The block that starts with the line ending at [i] is a key and nothing else: whole lines, one
   short line behind them at most, and the line that ends it. *)
let rec is_whole_key text i ~behind_a_line =
  let first = skip_breaks text i in
  let past = skip text first Prose.is_key_char in
  if past - first >= Prose.key_line && not (Prose.is_path text ~first ~past)
  then is_whole_key text past ~behind_a_line:true
  else
    behind_a_line
    && ends_a_key text ~first ~past
    && Option.is_some (Prose.key_end_past text (skip_breaks text past))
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
  let plain extra = alt [ rg 'a' 'z'; rg 'A' 'Z'; rg '0' '9'; set ("-._~%!*+=" ^ extra) ] in
  compile (seq [ str "://"; rep (plain ""); char ':'; rep1 (plain ":@"); char '@' ])
;;

(* [https://u:$(run)@h], [https://a:b;run;c@d], [https://a:b;run$IFS@h] and
   [{env,A=://x:1,run,@}]. One [&] or [;] alone is a sign in a password: what is behind it goes on
   to the host. *)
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
  || String.contains credential ','
  || String.contains credential '\''
  || Re.execp substitution credential
;;

(* {1 One text} *)

(* The password in [$(echo -n user:1a2b | base64)], which stands behind a [Basic]. *)
let encoded_passwords =
  let open Re in
  let blanks = rep1 (set " \t") in
  let sign = set "\"'" in
  let quote_sign = opt (seq [ opt (char '\\'); sign ]) in
  let char_but signs = compl [ set (" \t\n\r\011\012\"'`$|;&()<>\\" ^ signs) ] in
  let option =
    alt [ seq [ char '-'; rep1 (set "neE") ]; seq [ opt sign; str "%s"; opt sign ] ]
  in
  let pair =
    compile
      (seq
         [ bow
         ; alt [ str "echo"; str "printf" ]
         ; rep (seq [ blanks; option ])
         ; blanks
         ; quote_sign
         ; rep (char_but ":")
         ; char ':'
         ; group (rep1 (char_but ""))
         ; quote_sign
         ; rep (set " \t")
         ; char '|'
         ; rep (set " \t")
         ; str "base64"
         ; eow
         ])
  in
  fun text ->
    all pair (Secret_patterns.with_ascii_words text)
    |> List.map (fun found -> Group.offset found 1)
;;

(* Where [redact_text] would mask on into the command: it takes a header to the
   end of its line, a key block with no end to the end of the text, [$(..)] as
   part of a password, a name that starts with [sk-], and in [A=bearer run1] the
   program that runs. It does not see a name cut at one of these. *)
let seams text ~headers ~bearers ~is_a_token =
  let bearers = List.map (fun { Prose.token; _ } -> token) bearers in
  let headers = List.map (fun { Prose.name_stop; _ } -> name_stop) headers in
  let keys =
    List.filter_map
      (fun (first, past) ->
         if is_whole_key text past ~behind_a_line:false then None else Some (first + 1))
      (Prose.offsets Prose.key_begin text)
  in
  let urls =
    List.filter_map
      (fun (first, past) ->
         if holds_a_command (String.sub text first (past - first)) then Some (first + 1) else None)
      (Prose.offsets Secret_patterns.url_credential_re text)
  in
  let names =
    List.filter_map
      (fun first -> if is_a_token first then None else Some (first + 1))
      (Prose.sk_names text)
  in
  List.sort_uniq Int.compare (bearers @ headers @ keys @ urls @ names)
;;

module Positions = Set.Make (Int)

(* All places are read in [text] as it is: a mask can take the [#] or the quote sign that tells
   what is quoted. A token goes after [redact_text] has seen it whole, for a known secret can go
   on where a token ends. *)
let redact ~redact_text text =
  let text = Command.redact_http_login ~in_prose:false text in
  let headers = Prose.headers text in
  let bearers = Prose.bearers text in
  let reading = lazy (Command.read_quotes text) in
  let is_masked ({ Prose.scheme; token; token_past } as bearer) =
    Prose.is_token text bearer
    &&
    match Command.token_place (Lazy.force reading) scheme with
    | None -> false
    | Some Command.Given -> true
    (* Not in [grep Bearer app2.log]. *)
    | Some Command.Can_run -> looks_made text (token, token_past)
  in
  let tokens =
    List.filter is_masked bearers |> List.map (fun { Prose.token; _ } -> token) |> Positions.of_list
  in
  let is_a_token i = Positions.mem i tokens in
  let regions =
    match headers with
    | [] -> []
    | _ :: _ -> regions text (Lazy.force reading) headers
  in
  let read = lazy (reads_variable text) in
  let is_read name = Lazy.force read name in
  let part from stop =
    let shown = redact_text (String.sub text from (stop - from)) in
    let past = if is_a_token from then run_past shown 0 else 0 in
    if past > 0 then cover shown [ 0, past ] else shown
  in
  (* The text from [from] to [stop], and the cuts that are behind it. *)
  let rec show from cuts ~stop parts =
    match cuts with
    | cut :: cuts when cut <= from -> show from cuts ~stop parts
    | cut :: cuts when cut < stop -> show cut cuts ~stop (part from cut :: parts)
    | cuts -> String.concat "" (List.rev (part from stop :: parts)), cuts
  in
  let show_region
        (from, cuts, shown)
        { header = { Prose.name; name_stop; value; _ }; place; stop }
    =
    let before, cuts = show from cuts ~stop:name_stop [] in
    let region, cuts = show name_stop cuts ~stop [] in
    let front =
      let is_quoted = List.exists (starts_at text (name - 1)) [ "\""; "'"; "`" ] in
      let first = if is_quoted then name - 1 else name in
      String.sub text first (name_stop - first)
    in
    let region = mask_value region ~front ~value:(value - name_stop) ~place ~is_read in
    stop, cuts, region :: before :: shown
  in
  let from, cuts, shown =
    List.fold_left show_region (0, seams text ~headers ~bearers ~is_a_token, []) regions
  in
  let rest, _ = show from cuts ~stop:(String.length text) [] in
  let text = String.concat "" (List.rev (rest :: shown)) in
  let text = cover text (Prose.offsets plain_url_credential_re text) in
  let text = cover text (key_lines text) in
  match headers with
  | _ :: _ when Command.defines_no_name (Lazy.force reading) ->
    cover text (encoded_passwords text)
  | [] | _ :: _ -> text
;;

let redact_strings ~on_string json =
  Command.mask_values ~names_secret:Secret_patterns.is_sensitive_key json
  |> Secret_patterns.redact_json_by ~masks_key:(Fun.const false) ~on_string
;;

let redact_json ~redact_text json = redact_strings ~on_string:(redact ~redact_text) json

let redact_arguments ~redact_text arguments =
  match Yojson.Safe.from_string arguments with
  | exception Yojson.Json_error _ -> redact ~redact_text arguments
  | json -> redact_json ~redact_text json |> Yojson.Safe.to_string |> redact ~redact_text
;;
