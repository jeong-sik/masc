(* Comment-preserving, line-based TOML editing.

   TOML round-tripping through a parser drops comments (Otoml discards them at the
   lexer and has no comment AST node), so any edit that regenerates the file from
   a parsed value destroys operator documentation. This module edits the original
   text at line granularity: it locates a target table by header, replaces or
   appends exactly the key line(s) being changed, and passes every other line —
   comments, blanks, other keys, other tables — through unchanged. *)

open Result.Syntax

(* ── string / line helpers ─────────────────────────────────────────────── *)

let escape_string s =
  let buf = Buffer.create (String.length s) in
  String.iter
    (function
      | '"' -> Buffer.add_string buf "\\\""
      | '\\' -> Buffer.add_string buf "\\\\"
      | '\n' -> Buffer.add_string buf "\\n"
      | '\r' -> Buffer.add_string buf "\\r"
      | '\t' -> Buffer.add_string buf "\\t"
      | c when Char.code c < 0x20 || Char.code c = 0x7f ->
        (* TOML refuses a raw control character inside a basic string, so a
           value carrying one would kill the line it lands on. *)
        Buffer.add_string buf (Printf.sprintf "\\u%04X" (Char.code c))
      | c -> Buffer.add_char buf c)
    s;
  Buffer.contents buf
;;

(* A TOML bare key is letters, digits, underscore and dash. Anything else has
   to be quoted, and a dot most of all: [edgar.a.poe = "Yuna"] is not one key
   with dots in it, it is a path into nested tables, so the mapping written is
   not the mapping meant and the read-back refuses it.

   {!key_of_line} has always understood a quoted key. Only the writing side
   never produced one, so a key that needed quotes could not round-trip. *)
let bare_key key =
  key <> ""
  && String.for_all (function
    | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '-' -> true
    | _ -> false) key
;;

let render_key key =
  if bare_key key
  then key
  else Printf.sprintf "\"%s\"" (escape_string key)
;;

let scalar_line ~key ~value =
  Printf.sprintf "%s = \"%s\"" (render_key key) (escape_string value)
;;

(* Multi-line array block: [key = \[], one indented element per line, then a
   closing []]. Mirrors the checked-in runtime.toml panel layout. *)
let multiline_array_lines ~key elements =
  (Printf.sprintf "%s = [" (render_key key) :: List.map (Printf.sprintf "  %s,") elements) @ [ "]" ]
;;

let split_lines content =
  if String.equal content "" then [], false
  else (
    let len = String.length content in
    let trailing_newline = Char.equal content.[len - 1] '\n' in
    let parts = String.split_on_char '\n' content in
    let lines =
      if trailing_newline
      then (
        match List.rev parts with
        | "" :: rest -> List.rev rest
        | _ -> parts)
      else parts
    in
    lines, trailing_newline)
;;

let join_lines lines ~trailing_newline =
  match lines with
  | [] -> if trailing_newline then "\n" else ""
  | _ ->
    let body = String.concat "\n" lines in
    if trailing_newline then body ^ "\n" else body
;;

(* ── table headers ─────────────────────────────────────────────────────── *)

(* A table header by the key path the TOML grammar reads out of it. [\[a.b\]]
   and [\[\[a.b\]\]] carry the same path and mean different things to a
   loader, so they are kept apart. *)
type header =
  | Table of string list
  | Table_array of string list

let equal_header a b =
  match a, b with
  | Table x, Table y | Table_array x, Table_array y -> List.equal String.equal x y
  | Table _, Table_array _ | Table_array _, Table _ -> false
;;

(* A line is a table header when it parses on its own as a TOML document
   whose only content is one empty table. [\[egress.keepers.alder\]],
   [\[ egress . keepers . "alder" \]] and [\[egress.keepers.'alder'\] # note]
   all read as the path egress, keepers, alder and nothing else; the spelling
   (whitespace inside the brackets or around the dots, quoted or bare keys, a
   trailing comment) is the grammar's to decide, which is what keeps this
   editor and the loader agreeing on which table a line opens. Both pass the
   text through [Otoml_strings] first: Otoml alone reads eight hex digits
   after a [\u] where TOML reads four, so the line ["caf\u00e9abcd"] would
   open no table here while the loader opens the one named caf, U+00E9, abcd.

   A line that does not parse alone is not a header. Headers are one line in
   TOML, so a continuation line of a multi-line array or string cannot be one,
   and the parser's message has nothing to add to that. *)
let header_of_line line =
  (* A CRLF file leaves a \r on every line, and the parser reads that as part
     of the header rather than as the line ending it is. *)
  let line = String.trim line in
  let rec walk acc = function
    | Otoml.TomlTable [ (key, child) ] ->
      (match child with
       | Otoml.TomlTable [] -> Some (Table (List.rev (key :: acc)))
       | Otoml.TomlTableArray [] -> Some (Table_array (List.rev (key :: acc)))
       | Otoml.TomlTable (_ :: _) -> walk (key :: acc) child
       | Otoml.TomlTableArray [ TomlTable [] ] ->
         (* otoml 2.x reads [[a.b]] as an array holding one empty table;
            otoml 1.x reads the empty array itself. *)
         Some (Table_array (List.rev (key :: acc)))
       | Otoml.TomlTableArray (_ :: _)
       | Otoml.TomlInlineTable _
       | Otoml.TomlArray _
       | Otoml.TomlString _
       | Otoml.TomlInteger _
       | Otoml.TomlFloat _
       | Otoml.TomlBoolean _
       | Otoml.TomlOffsetDateTime _
       | Otoml.TomlLocalDateTime _
       | Otoml.TomlLocalDate _
       | Otoml.TomlLocalTime _ -> None)
    | Otoml.TomlTable ([] | _ :: _ :: _)
    | Otoml.TomlInlineTable _
    | Otoml.TomlTableArray _
    | Otoml.TomlArray _
    | Otoml.TomlString _
    | Otoml.TomlInteger _
    | Otoml.TomlFloat _
    | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _
    | Otoml.TomlLocalDateTime _
    | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _ -> None
  in
  (* The grammar requires an opening bracket for either header kind.
     Avoid running a TOML parser over every assignment and comment. *)
  if String.equal line "" || not (Char.equal line.[0] '[') then None
  else match Otoml_strings.parse line with
  | Ok document -> walk [] document
  | Error _not_a_document_on_its_own -> None
;;

let is_table_header line =
  match header_of_line line with
  | Some (Table _ | Table_array _) -> true
  | None -> false
;;

(* The comment after a header is found by the grammar, not by the first [#]: a
   quoted key may hold one. The comment starts at the first [#] whose prefix
   still reads as the same header, and the spaces before it come along. *)
let header_trailing_comment line =
  match header_of_line line with
  | None -> None
  | Some header ->
    let length = String.length line in
    let rec find from =
      match String.index_from_opt line from '#' with
      | None -> None
      | Some at ->
        (match header_of_line (String.sub line 0 at) with
         | Some prefix when equal_header prefix header ->
           let rec header_end index =
             if index > 0 && (Char.equal line.[index - 1] ' ' || Char.equal line.[index - 1] '\t')
             then header_end (index - 1)
             else index
           in
           let start = header_end at in
           Some (String.sub line start (length - start))
         | Some _ | None -> find (at + 1))
    in
    find 0
;;

(* [is_table ~path line]: [line] opens the standard table [\[path\]]. [path] is
   the text between the brackets as a writer emits it, so the grammar reads it
   the way it reads the line: a quoted segment is one key and a bare dotted
   one is a nested path, in both. A [path] that is not itself a header opens
   no line, and the table a writer then appends carries that same text. *)
let is_table ~path =
  let expected = header_of_line (Printf.sprintf "[%s]" path) in
  fun line ->
    match expected, header_of_line line with
    | Some expected, Some found -> equal_header expected found
    | Some _, None | None, Some _ | None, None -> false
;;

let rec split_at n xs =
  if n <= 0 then [], xs
  else
    match xs with
    | [] -> [], []
    | x :: rest ->
      let before, after = split_at (n - 1) rest in
      x :: before, after
;;

let find_index pred xs =
  let rec loop index = function
    | [] -> None
    | x :: rest -> if pred x then Some index else loop (index + 1) rest
  in
  loop 0 xs
;;

(* [parse_dotted_key raw] reads a dotted key into its path: every segment is
   one basic string (["a"]), one literal string (['a']), or one bare key
   ([a]), and a dot after a segment keeps the loop going, so ["a"].b.'c'] is
   ["a"; "b"; "c"] while ["a.b"] stays the single segment ["a.b"]. *)
let parse_dotted_key raw =
  let len = String.length raw in
  if len = 0 then None
  else (
    let hex_digit = function
      | '0' .. '9' as c -> Some (Char.code c - Char.code '0')
      | 'a' .. 'f' as c -> Some (Char.code c - Char.code 'a' + 10)
      | 'A' .. 'F' as c -> Some (Char.code c - Char.code 'A' + 10)
      | _ -> None
    in
    let hex_at index count =
      let rec loop i acc =
        if i >= count then Some acc
        else (
          match hex_digit raw.[index + i] with
          | Some d -> loop (i + 1) (acc * 16 + d)
          | None -> None)
      in
      if index + count > len then None else loop 0 0
    in
    (* One basic-string segment at [start]; [(_, next)] is the index just
       past its closing quote. The escapes are TOML 1.0's, read as the loader
       reads them; any other escape, or a [\\u] that names no scalar value,
       makes the loader refuse the line, so the key is unreadable here too
       rather than read as a different key. *)
    let quoted_segment start =
      let buf = Buffer.create (len - start) in
      let rec loop index =
        if index >= len then None
        else (
          match raw.[index] with
          | '"' -> Some (Buffer.contents buf, index + 1)
          | '\\' when index + 1 < len ->
            let next = index + 2 in
            let unicode digits =
              match hex_at next digits with
              | Some code when Uchar.is_valid code ->
                Buffer.add_utf_8_uchar buf (Uchar.of_int code);
                loop (next + digits)
              | Some _ | None -> None
            in
            (match raw.[index + 1] with
             | '"' -> Buffer.add_char buf '"'; loop next
             | '\\' -> Buffer.add_char buf '\\'; loop next
             | 'n' -> Buffer.add_char buf '\n'; loop next
             | 'r' -> Buffer.add_char buf '\r'; loop next
             | 't' -> Buffer.add_char buf '\t'; loop next
             | 'b' -> Buffer.add_char buf '\b'; loop next
             | 'f' -> Buffer.add_char buf '\012'; loop next
             | 'u' -> unicode 4
             | 'U' -> unicode 8
             | _ -> None)
          | c -> Buffer.add_char buf c; loop (index + 1))
      in
      loop (start + 1)
    in
    (* One literal-string segment at [start]. *)
    let literal_segment start =
      match String.index_from_opt raw (start + 1) '\'' with
      | None -> None
      | Some end_index ->
        Some (String.sub raw (start + 1) (end_index - start - 1), end_index + 1)
    in
    (* One bare segment at [start], up to the next dot. *)
    let bare_segment start =
      let end_index =
        match String.index_from_opt raw start '.' with
        | None -> len
        | Some i -> i
      in
      let seg = String.sub raw start (end_index - start) |> String.trim in
      if bare_key seg then Some (seg, end_index) else None
    in
    let is_blank = function ' ' | '\t' -> true | _ -> false in
    let skip_blank index =
      let rec loop i = if i < len && is_blank raw.[i] then loop (i + 1) else i in
      loop index
    in
    let segment index =
      if index >= len then None
      else if Char.equal raw.[index] '"' then quoted_segment index
      else if Char.equal raw.[index] '\'' then literal_segment index
      else bare_segment index
    in
    let rec dotted acc index =
      match segment index with
      | None -> None
      | Some (seg, next) ->
        let acc = seg :: acc in
        let p = skip_blank next in
        if p >= len then Some (List.rev acc)
        else if Char.equal raw.[p] '.' then dotted acc (skip_blank (p + 1))
        else None
    in
    dotted [] (skip_blank 0))
;;

(* A text that is one key path from its first character to its last. A header
   or an assignment built around the text would read less than all of it: the
   header takes a closing bracket followed by a comment, the assignment ends
   the key at the first [=]. *)
let key_path_of_string text =
  let control ch = (Char.code ch < 32 && ch <> '\t') || Char.code ch = 127 in
  if String.exists control text || not (String.is_valid_utf_8 text)
  then None
  else parse_dotted_key text
;;

(* The assignment separator is the first [=] outside a quoted key segment:
   a key like ["a=b"] carries its own [=] and must not end the search. *)
let find_assignment_eq line =
  let len = String.length line in
  let rec loop index =
    if index >= len then None
    else (
      match line.[index] with
      | '=' -> Some index
      | '"' ->
        let rec skip i =
          if i >= len then i
          else if Char.equal line.[i] '\\' then skip (i + 2)
          else if Char.equal line.[i] '"' then i + 1
          else skip (i + 1)
        in
        loop (skip (index + 1))
      | '\'' ->
        let rec skip i =
          if i >= len then i
          else if Char.equal line.[i] '\'' then i + 1
          else skip (i + 1)
        in
        loop (skip (index + 1))
      | _ -> loop (index + 1))
  in
  loop 0
;;

(* [key_path_of_line line] is the key path of a [key = value] line, or [None]
   for comments, blanks, and non-assignment lines. Quoted/literal segments are
   unescaped, and a bare dotted key splits into its path: [a.b] is ["a"; "b"]
   while ["a.b"] is ["a.b"]. Comment and blank lines return [None], so
   editors never match them. [key_of_line] flattens that path with ['.'] for
   callers that want one display string. *)
let key_path_of_line line =
  let trimmed = String.trim line in
  if String.equal trimmed "" || Char.equal trimmed.[0] '#'
  then None
  else (
    match find_assignment_eq trimmed with
    | None -> None
    | Some eq_index ->
      let key_part = String.sub trimmed 0 eq_index |> String.trim in
      parse_dotted_key key_part)
;;

let key_of_line line =
  match key_path_of_line line with
  | Some path -> Some (String.concat "." path)
  | None -> None
;;

let render_path path = String.concat "." (List.map render_key path)

let path_segments path =
  match header_of_line (Printf.sprintf "[%s]" path) with
  | Some (Table segments) | Some (Table_array segments) -> segments
  | None -> []
;;

let rec is_prefix prefix segments =
  match prefix, segments with
  | [], _ -> true
  | left :: rest_prefix, right :: rest_segments ->
    String.equal left right && is_prefix rest_prefix rest_segments
  | _ :: _, [] -> false
;;

(* ── which lines carry structure ───────────────────────────────────────── *)

(* A line-based editor has to know which lines it may read as structure. A TOML
   value can span lines in three shapes -- a triple-double-quoted string, a
   triple-single-quoted string, and a bracketed array -- and a line inside one
   of them looks exactly like a header or an assignment. A multi-line string
   carrying the text [voice.stt.fallback] on a line of its own reads as a table
   header to anything that looks at lines alone.

   Ending a section at such a line ends it in the wrong place. Reading an
   assignment inside such a string as a key is worse: the edit lands inside the
   string literal, the file still parses, and the loader keeps the old value,
   so the setting reads as saved and does not take. Both were measured against
   this module before this scanner existed.

   The scanner tracks only what it takes to answer one question: may this line
   be read as structure. It is not a TOML parser and does not try to be one.
   Where it decides that a multi-line string ends, it follows the TOML rule:
   up to two quotes may sit right before the closing delimiter. *)

type quote =
  | Basic (* inside a triple-double-quoted string *)
  | Literal (* inside a triple-single-quoted string *)

type scan =
  { quote : quote option
  ; depth : int (* open arrays and inline tables *)
  }

type inline_token = Open_inline | Close_inline | Comma | Equal | Comment

let outside = { quote = None; depth = 0 }

(* A line may be read as structure when no value from an earlier line is still
   open across it. *)
let is_structural state = Option.is_none state.quote && state.depth = 0

(* A multi-line string opens and closes with three quotes. *)
let delimiter_length = 3

let skip_basic_string line index =
  let length = String.length line in
  let rec loop index =
    if index >= length
    then index
    else (
      match line.[index] with
      | '\\' -> loop (index + 2)
      | '"' -> index + 1
      | _ -> loop (index + 1))
  in
  loop index
;;

let skip_literal_string line index =
  let length = String.length line in
  let rec loop index =
    if index >= length
    then index
    else if Char.equal line.[index] '\''
    then index + 1
    else loop (index + 1)
  in
  loop index
;;

(* The state [line] leaves behind, given the state it started in. A header line
   is returned unchanged: its brackets open a table, not an array, and counting
   them as array depth would swallow the rest of the file. *)
let scan_line ?(on_inline_token = fun _ _ _ -> ()) state line =
  if is_structural state && is_table_header line
  then state
  else (
    let length = String.length line in
    let at index needle =
      index + String.length needle <= length
      && String.equal (String.sub line index (String.length needle)) needle
    in
    let run_end index character =
      let rec loop index =
        if index < length && Char.equal line.[index] character then loop (index + 1) else index
      in
      loop index
    in
    (* Four quotes after x are x and a quote, then the close. A run of three or
       more quotes closes the string after the whole run, not after its first
       three; a shorter run is content. *)
    let rec walk index state =
      if index >= length
      then state
      else (
        match state.quote with
        | Some Basic ->
          if Char.equal line.[index] '"'
          then (
            let after = run_end index '"' in
            if after - index >= delimiter_length
            then walk after { state with quote = None }
            else walk after state)
          else if Char.equal line.[index] '\\'
          then walk (index + 2) state
          else walk (index + 1) state
        | Some Literal ->
          if Char.equal line.[index] '\''
          then (
            let after = run_end index '\'' in
            if after - index >= delimiter_length
            then walk after { state with quote = None }
            else walk after state)
          else walk (index + 1) state
        | None ->
          (match line.[index] with
           (* A comment runs to the end of the line, inside an array too. *)
           | '#' -> on_inline_token index state.depth Comment; state
           | '"' when at index {|"""|} ->
             walk (index + delimiter_length) { state with quote = Some Basic }
           | '\'' when at index "'''" ->
             walk (index + delimiter_length) { state with quote = Some Literal }
           | '"' -> walk (skip_basic_string line (index + 1)) state
           | '\'' -> walk (skip_literal_string line (index + 1)) state
           | '{' ->
             on_inline_token index state.depth Open_inline;
             walk (index + 1) { state with depth = state.depth + 1 }
           | '}' ->
             on_inline_token index state.depth Close_inline;
             walk (index + 1) { state with depth = max 0 (state.depth - 1) }
           | '[' -> walk (index + 1) { state with depth = state.depth + 1 }
           | ']' -> walk (index + 1) { state with depth = max 0 (state.depth - 1) }
           | ',' -> on_inline_token index state.depth Comma; walk (index + 1) state
           | '=' -> on_inline_token index state.depth Equal; walk (index + 1) state
           | _ -> walk (index + 1) state))
    in
    walk 0 state)
;;

let structural_lines lines =
  let rec loop state acc = function
    | [] -> List.rev acc
    | line :: rest -> loop (scan_line state line) (is_structural state :: acc) rest
  in
  loop outside [] lines
;;

(* [find_structural_index pred lines] is {!find_index} restricted to lines that
   carry structure, so a match inside a multi-line value is not one. *)
let find_structural_index pred lines =
  let rec loop index state = function
    | [] -> None
    | line :: rest ->
      if is_structural state && pred line
      then Some index
      else loop (index + 1) (scan_line state line) rest
  in
  loop 0 outside lines
;;

let has_table content ~path =
  let lines, _trailing = split_lines content in
  Option.is_some (find_structural_index (is_table ~path) lines)
;;

let table_paths content =
  let lines, _trailing = split_lines content in
  List.combine lines (structural_lines lines)
  |> List.filter_map (fun (line, structural) ->
    match structural, header_of_line line with
    | true, Some (Table path) -> Some path
    | true, (Some (Table_array _) | None) | false, (Some _ | None) -> None)
;;

(* [scan_line] reads no further into a header, so the comment after one is
   asked for by itself. *)
let comment_count content =
  let lines, _trailing = split_lines content in
  let count = ref 0 in
  let on_inline_token _ _ = function
    | Comment -> incr count
    | Open_inline | Close_inline | Comma | Equal -> ()
  in
  let read state line =
    if is_structural state && Option.is_some (header_trailing_comment line) then incr count;
    scan_line ~on_inline_token state line
  in
  let (_ : scan) = List.fold_left read outside lines in
  !count
;;

(* ── values to hide ───────────────────────────────────────────────────── *)

(* [hidden] is the depth of the assignment whose value is being left out. Its
   value ends at the comma or the closing brace of that depth. One at depth 0
   has neither, so it runs until a line starts outside every value.

   [keys] holds the keys whose values are open around the text, each with its
   depth, the innermost first. *)
type masking =
  { scan : scan
  ; hidden : int option
  ; keys : (int * string list) list
  }

let unmasked = { scan = outside; hidden = None; keys = [] }

(* The keys written outside [depth]. *)
let keys_around depth keys = List.filter (fun (at, (_ : string list)) -> at < depth) keys

(* [secret] and [noted] say whether a key is one to hide, in the file and in
   the text of its comments. *)
let rec mask_line ~secret ~noted ~mask masking line =
  let length = String.length line in
  let text first last = String.sub line first (last - first) in
  let alone text = snd (mask_line ~secret:noted ~noted ~mask unmasked text) in
  let structural = is_structural masking.scan in
  match if structural then header_trailing_comment line else None with
  | Some comment ->
    { unmasked with scan = masking.scan }, text 0 (length - String.length comment) ^ alone comment
  | None ->
    let hidden, keys = if structural then None, [] else masking.hidden, masking.keys in
    let tokens = ref [] in
    let scan =
      scan_line
        ~on_inline_token:(fun index depth token -> tokens := (index, depth, token) :: !tokens)
        masking.scan
        line
    in
    let blank index = Char.equal line.[index] ' ' || Char.equal line.[index] '\t' in
    let rec value_end index =
      if index > 0 && blank (index - 1) then value_end (index - 1) else index
    in
    let out = Buffer.create length in
    (* [shown] is the first byte not written yet, [key] where a key may start. *)
    let rec walk ~shown ~key ~keys hidden = function
      | [] ->
        if Option.is_none hidden then Buffer.add_string out (text shown length);
        hidden, keys
      | (index, depth, token) :: rest ->
        let keys =
          match token with
          | Close_inline -> keys_around depth keys
          | Open_inline | Comma | Equal | Comment -> keys
        in
        (match hidden, token with
         | Some opened, (Comma | Close_inline) when opened > 0 && depth = opened ->
           walk ~shown:(value_end index) ~key:(index + 1) ~keys None rest
         | Some _, (Open_inline | Close_inline | Comma | Equal | Comment) ->
           walk ~shown ~key ~keys hidden rest
         | None, Equal ->
           let written = String.trim (text key index) in
           let keys = keys_around depth keys in
           let within = List.concat_map snd (List.rev keys) in
           let path = Option.value ~default:[ written ] (parse_dotted_key written) in
           let keys = (depth, path) :: keys in
           if secret ~within written
           then (
             Buffer.add_string out (text shown (index + 1));
             Buffer.add_string out (" " ^ mask);
             walk ~shown ~key ~keys (Some depth) rest)
           else walk ~shown ~key:(index + 1) ~keys None rest
         | None, Comment ->
           Buffer.add_string out (text shown (index + 1));
           Buffer.add_string out (alone (text (index + 1) length));
           None, keys
         | None, (Open_inline | Close_inline | Comma) ->
           walk ~shown ~key:(index + 1) ~keys None rest)
    in
    (match hidden with
     | None -> ()
     | Some (_ : int) ->
       let rec indent index =
         if index < length && blank index then indent (index + 1) else index
       in
       Buffer.add_string out (text 0 (indent 0) ^ mask));
    let hidden, keys = walk ~shown:0 ~key:0 ~keys hidden (List.rev !tokens) in
    { scan; hidden; keys }, Buffer.contents out
;;

let is_comment line = String.starts_with ~prefix:"#" (String.trim line)

(* The table a line that is only a comment would open without its marks. *)
let rec commented_header line =
  let line = String.trim line in
  if is_comment line
  then (
    let text = String.sub line 1 (String.length line - 1) in
    match header_of_line text with
    | Some (Table path | Table_array path) -> Some path
    | None -> commented_header text)
  else None
;;

(* [commented] holds the tables commented out above a line, the last first. A
   comment does not say which table its setting belongs to, and prose in
   brackets reads as a header too. So a setting in a comment is asked as one of
   every table in the same run of comments, and of the table the file is in.
   Past the run, only the last one is kept. *)
let mask_values ~secret ~mask lines =
  let under tables ~within key =
    List.exists (fun table -> secret ~table:(table @ within) key) tables
  in
  let read (table, commented, masking) line =
    let table, commented =
      if not (is_structural masking.scan)
      then table, commented
      else (
        match header_of_line line, commented_header line with
        | Some (Table path | Table_array path), _ -> path, []
        | None, Some path -> table, path :: commented
        | None, None ->
          table, if is_comment line then commented else List.filteri (fun at _ -> at = 0) commented)
    in
    let masking, shown =
      mask_line ~secret:(under [ table ]) ~noted:(under (table :: commented)) ~mask masking line
    in
    (table, commented, masking), shown
  in
  snd (List.fold_left_map read ([], [], unmasked) lines)
;;

(* ── values left open ─────────────────────────────────────────────────── *)

(* A value whose opening the scanner saw and whose end it never reached. Every
   later header and key then reads as part of that value, so an edit can only
   guess where the value was meant to end: setting the key would replace the
   rest of the file with one line, and removing a table would take every table
   after it. The output of such a guess loads, so a check of the result does
   not catch it. Every edit below refuses such a file instead. *)
type unclosed_value =
  { line : int
  ; key : string option
  }

let unclosed_value_message { line; key } =
  let named = match key with Some key -> Printf.sprintf " (%s)" key | None -> "" in
  Printf.sprintf
    "line %d%s opens a value that is still open at the end of the file, so the \
     editor cannot tell where it ends and changed nothing; close the value, then retry"
    line named
;;

(* The value still open when [lines] run out, named by the line it opened on.
   Only the line number and key are kept: the line itself may carry a secret. *)
let find_unclosed_value lines =
  let rec loop index open_since state = function
    | [] -> open_since
    | line :: rest ->
      let next = scan_line state line in
      let open_since =
        if is_structural next
        then None
        else if is_structural state
        then Some { line = index + 1; key = key_of_line line }
        else open_since
      in
      loop (index + 1) open_since next rest
  in
  loop 0 None outside lines
;;

(* ── what the editors refuse ───────────────────────────────────────────── *)

type refusal =
  | Unclosed of unclosed_value
  | Unparsable of string
  | Key_held_as_table of string

let refusal_message = function
  | Unclosed unclosed -> unclosed_value_message unclosed
  | Unparsable detail ->
    Printf.sprintf
      "the file does not parse as TOML (%s), so the editor changed nothing; fix the file, \
       then retry"
      detail
  | Key_held_as_table key ->
    Printf.sprintf
      "%s is a table here, opened by a dotted key or a table header under it, not a value \
       on one line, so the editor changed nothing"
      key
;;

let parse_for_edit content =
  let* normalized = Otoml_strings.normalize_editor_source content in
  Otoml.Parser.from_string_result normalized
;;

(* The lines of a file the editors may change: every value closes, and the
   grammar reads the whole text. The scanner counts brackets and quotes and
   nothing more, so a file the grammar refuses can still close by its count.
   In [k = \[1, 2], then [other = 1], then [m = \[3\]\]], the stray bracket on
   the last line closes the array the first line opened. Setting [k] would then
   replace all three lines with one, the file that comes out loads, and [other]
   and [m] are gone without a word. A file that does not parse is refused
   whole, and nothing in it is repaired. *)
let readable_lines content =
  let lines, trailing_newline = split_lines content in
  match find_unclosed_value lines with
  | Some unclosed -> Error (Unclosed unclosed)
  | None ->
    (match parse_for_edit content with
     | Ok (_ : Otoml.t) -> Ok (lines, trailing_newline)
     | Error detail -> Error (Unparsable detail))
;;

(* ── typed values ─────────────────────────────────────────────────────── *)

type value =
  | String of string
  | Int of int
  | Float of float
  | Bool of bool
  | String_list of string list
  | Inline_table of (string * value) list

(* The shortest spelling that reads back as the same float. [%.17g] round-trips
   every double but renders 0.1 as 0.10000000000000001, so precision climbs
   until the rendering parses back equal. [nan] never compares equal to itself
   and falls through to the 17-digit form, which is spelled [nan] either way. *)
let exact_integer_bound = Float.pow 2. 53.

let float_text v =
  let rec shortest precision =
    if precision > 17
    then Printf.sprintf "%.17g" v
    else (
      let rendered = Printf.sprintf "%.*g" precision v in
      match float_of_string_opt rendered with
      | Some parsed when Float.equal parsed v -> rendered
      | Some _ | None -> shortest (precision + 1))
  in
  (* [%g] switches to an exponent once the exponent reaches the precision, so
     the shortest round-trip form of 120 is [1.2e+02]. A whole number below
     2^53 is an exact integer, and [%.1f] spells it digit for digit. *)
  let rendered =
    if Float.is_integer v && Float.abs v < exact_integer_bound
    then Printf.sprintf "%.1f" v
    else shortest 1
  in
  let has character = String.exists (Char.equal character) rendered in
  (* A float rendered without a point or exponent reads back as an integer, and
     a field declared float is then refused by type. [nan] and [inf] carry no
     point and must not gain one. *)
  if has '.' || has 'e' || has 'E' || has 'n' || has 'i' then rendered else rendered ^ ".0"
;;

let basic_string v = Printf.sprintf "\"%s\"" (escape_string v)

let rec value_text = function
  | String v -> basic_string v
  | Int v -> string_of_int v
  | Float v -> float_text v
  | Bool v -> string_of_bool v
  | String_list vs -> "[" ^ String.concat ", " (List.map basic_string vs) ^ "]"
  | Inline_table [] -> "{}"
  | Inline_table pairs ->
    "{ "
    ^ String.concat ", "
        (List.map (fun (k, v) -> render_key k ^ " = " ^ value_text v) pairs)
    ^ " }"
;;

let value_line ~key ~value = render_key key ^ " = " ^ value_text value

(* ── section-scoped edits ───────────────────────────────────────────────── *)

let update_table_lines lines ~path ~on_missing ~edit =
  match find_structural_index (is_table ~path) lines with
  | None -> on_missing lines
  | Some header_index ->
    let before, from_header = split_at header_index lines in
    (match from_header with
     | [] -> on_missing lines
     | header :: after_header ->
       let section_lines, after_section =
         match find_structural_index is_table_header after_header with
         | None -> after_header, []
         | Some next -> split_at next after_header
       in
       let* section = edit ~lines section_lines in
       Ok (before @ (header :: section) @ after_section))
;;

(* [with_table content ~path ~on_missing ~edit] locates the [\[path\]] table,
   splits it into (before, header, section_lines, after), runs [edit] on the
   section body (the lines up to the next table header of any kind, including
   array-of-tables), and reassembles. [on_missing] produces the whole updated
   line list when the table is absent. Trailing newline is normalized to true,
   matching the runtime editor. A file {!readable_lines} refuses is refused
   before anything is located. [edit] also gets every line of the file, since
   a header anywhere in it can open a table under one of the section's keys. *)
let with_table content ~path ~on_missing ~edit =
  let* lines, _trailing = readable_lines content in
  let* updated = update_table_lines lines ~path ~on_missing ~edit in
  Ok (join_lines updated ~trailing_newline:true)
;;

let has_key ~key line =
  match key_path_of_line line with
  | Some found -> List.equal String.equal found [ key ]
  | None -> false
;;

(* How a table body holds [key]. A dotted key in the body that starts with
   it ([key.x = 1], ["key".x = 1]) or a header naming a table under it
   ([\[table.key\]], [\[\[table.key.x\]\]], anywhere in [headers]) makes [key]
   a table. The table then has no [key] line to rewrite, and a [key = value]
   line added beside it makes the loader refuse the file. The key path is
   compared rather than the key text, so [foo.bar = 1] holds the table [foo]
   while ["foo.bar" = 1] holds a key of its own. *)
type key_in_body =
  | Assigned_at of int
  | Held_as_table
  | Not_held

let starts_dotted_key ~key line =
  match key_path_of_line line with
  | Some (first :: _ :: _) -> String.equal first key
  | Some ([] | [ _ ]) | None -> false
;;

let opens_table_under path line =
  match header_of_line line with
  | Some (Table found | Table_array found) -> is_prefix path found
  | None -> false
;;

let holds_as_table ~table ~headers ~key body =
  Option.is_some (find_structural_index (starts_dotted_key ~key) body)
  || Option.is_some (find_structural_index (opens_table_under (table @ [ key ])) headers)
;;

let key_in_body ~table ~headers ~key body =
  match find_structural_index (has_key ~key) body with
  | Some index -> Assigned_at index
  | None -> if holds_as_table ~table ~headers ~key body then Held_as_table else Not_held
;;

let held_as_table ~table ~key = Key_held_as_table (render_path (table @ [ key ]))

(* The continuation lines of the value opening on [opening], and the lines after
   it. A value can run past its own line -- a bracketed array, a triple-quoted
   string -- and a replacement that took only the first line would leave the
   rest of the old value behind as loose text the loader cannot read. [None]
   when [rest] runs out with the value still open. *)
let value_span ~opening rest =
  let state = scan_line outside opening in
  if is_structural state
  then Some ([], rest)
  else (
    let rec consume acc state = function
      | [] -> None
      | line :: tail ->
        let next = scan_line state line in
        if is_structural next then Some (List.rev (line :: acc), tail)
        else consume (line :: acc) next tail
    in
    consume [] state rest)
;;

let skip_value ~opening rest = Option.map snd (value_span ~opening rest)

(* [value_span] for the section editors below. They run only on content that
   {!readable_lines} passed, so every value closes before the lines run out;
   were one not to, keeping [rest] whole would lose nothing. *)
let split_value ~opening rest =
  match value_span ~opening rest with
  | Some span -> span
  | None -> [], rest
;;

let complete_assignment text =
  match Otoml_strings.parse (String.trim text) with
  | Ok (Otoml.TomlTable [ _ ]) -> true
  | Error _
  | Ok (Otoml.TomlTable ([] | _ :: _ :: _))
  | Ok (Otoml.TomlString _) | Ok (Otoml.TomlInteger _) | Ok (Otoml.TomlFloat _)
  | Ok (Otoml.TomlBoolean _) | Ok (Otoml.TomlOffsetDateTime _) | Ok (Otoml.TomlLocalDateTime _)
  | Ok (Otoml.TomlLocalDate _) | Ok (Otoml.TomlLocalTime _) | Ok (Otoml.TomlArray _)
  | Ok (Otoml.TomlInlineTable _) | Ok (Otoml.TomlTableArray _) -> false
;;

let trailing_comment_of_span ~opening ~extra_lines =
  let prefix_lines, closing =
    match List.rev extra_lines with
    | [] -> [], opening
    | last :: rev_middle -> opening :: List.rev rev_middle, last
  in
  let prefix_before =
    match prefix_lines with
    | [] -> ""
    | _ :: _ -> String.concat "\n" prefix_lines ^ "\n"
  in
  let rec comment from =
    match String.index_from_opt closing from '#' with
    | None -> if String.ends_with ~suffix:"\r" closing then "\r" else ""
    | Some at when complete_assignment (prefix_before ^ String.sub closing 0 at) ->
      let rec start index =
        if index > 0 && (closing.[index - 1] = ' ' || closing.[index - 1] = '\t')
        then start (index - 1)
        else index
      in
      let index = start at in
      String.sub closing index (String.length closing - index)
    | Some at -> comment (at + 1)
  in
  comment 0
;;

(* Where lines for a key the table does not hold yet go: below the table's
   last value line. The blank lines and comments after it stay where they are,
   above the next header, which such a comment usually describes. A line inside
   a multi-line value belongs to that value even when it looks like a comment or
   is empty. A table with no value yet takes the lines below the comments
   directly under its header. *)
let insert_into_section section_lines block =
  let blank_or_comment line =
    let trimmed = String.trim line in
    String.equal trimmed "" || Char.equal trimmed.[0] '#'
  in
  let rec last_value_line index state last = function
    | [] -> last
    | line :: rest ->
      let last =
        if is_structural state && blank_or_comment line then last else Some index
      in
      last_value_line (index + 1) (scan_line state line) last rest
  in
  let rec header_comments count = function
    | line :: rest when not (String.equal (String.trim line) "") && blank_or_comment line ->
      header_comments (count + 1) rest
    | _ :: _ | [] -> count
  in
  let at =
    match last_value_line 0 outside None section_lines with
    | Some index -> index + 1
    | None -> header_comments 0 section_lines
  in
  let before, after = split_at at section_lines in
  before @ block @ after
;;

(* [table] is the key path of the table the body belongs to, and [headers] the
   lines whose headers can open a table under one of its keys; see
   {!key_in_body}. *)
(* Comments attached to old list elements have no unambiguous new element.
   Keep them in order just above the replacement. The closing line is
   handled separately by [trailing_comment_of_span]. *)
let inside_list_comments opening extra_lines =
  let found = ref [] in
  let read state line =
    let on_inline_token index _ = function
      | Comment -> found := String.sub line index (String.length line - index) :: !found
      | Open_inline | Close_inline | Comma | Equal -> ()
    in
    scan_line ~on_inline_token state line
  in
  let rec before_last state = function
    | [] | [ _ ] -> List.rev !found
    | first :: rest -> before_last (read state first) rest
  in
  before_last outside (opening :: extra_lines)
;;

let replace_or_append_line ?(keep_list_comments = false) section_lines ~table ~headers ~key ~line =
  match key_in_body ~table ~headers ~key section_lines with
  | Not_held -> Ok (insert_into_section section_lines [ line ])
  | Held_as_table -> Error (held_as_table ~table ~key)
  | Assigned_at index ->
    let before, from_key = split_at index section_lines in
    (match from_key with
     | [] -> Ok (before @ [ line ])
     | opening :: rest ->
       let extra_lines, after = split_value ~opening rest in
       let notes = if keep_list_comments then inside_list_comments opening extra_lines else [] in
       let line = line ^ trailing_comment_of_span ~opening ~extra_lines in
       Ok (before @ notes @ (line :: after)))
;;

let replace_or_append_value section_lines ~table ~headers ~key ~value =
  let keep_list_comments = match value with
    | String_list _ -> true
    | String _ | Int _ | Float _ | Bool _ | Inline_table _ -> false in
  replace_or_append_line ~keep_list_comments section_lines ~table ~headers ~key ~line:(value_line ~key ~value)
;;

let remove_key section_lines ~table ~headers ~key =
  match key_in_body ~table ~headers ~key section_lines with
  | Not_held -> Ok section_lines
  | Held_as_table -> Error (held_as_table ~table ~key)
  | Assigned_at index ->
    let before, from_key = split_at index section_lines in
    (match from_key with
     | [] -> Ok before
     | opening :: rest -> Ok (before @ snd (split_value ~opening rest)))
;;

let append_section lines section =
  match List.rev lines with
  | [] -> section
  | last :: _ when String.equal (String.trim last) "" -> lines @ section
  | _ :: _ -> lines @ ("" :: section)
;;

(* A file without the [\[path\]] header gets one, unless a header elsewhere
   already opens a table under [key]: the appended line would then define that
   table a second time. *)
let append_table_section lines ~table ~key ~section =
  if holds_as_table ~table ~headers:lines ~key []
  then Error (held_as_table ~table ~key)
  else Ok (append_section lines section)
;;

let edit_table_text content ~path ~key ~value =
  let assignment text = render_key key ^ " = " ^ text in
  let table = path_segments path in
  let append_table lines =
    match value with
    | None ->
      if holds_as_table ~table ~headers:lines ~key []
      then Error (held_as_table ~table ~key)
      else Ok lines
    | Some value ->
      append_table_section lines ~table ~key
        ~section:[ Printf.sprintf "[%s]" path; assignment value ]
  in
  with_table content ~path ~on_missing:append_table ~edit:(fun ~lines section ->
    match value with
    | None -> remove_key section ~table ~headers:lines ~key
    | Some text -> replace_or_append_line section ~table ~headers:lines ~key ~line:(assignment text))
;;

let add_table content ~path =
  with_table
    content
    ~path
    ~on_missing:(fun lines -> Ok (append_section lines [ Printf.sprintf "[%s]" path ]))
    ~edit:(fun ~lines:_ section -> Ok section)
;;

let edit_table_value content ~path ~key ~value =
  edit_table_text content ~path ~key ~value:(Option.map value_text value)
;;

let edit_table_scalar content ~path ~key ~value =
  edit_table_value content ~path ~key ~value:(Option.map (fun text -> String text) value)
;;

let edit_table_int content ~path ~key ~value =
  edit_table_value content ~path ~key ~value:(Some (Int value))
;;

let edit_table_bool content ~path ~key ~value =
  edit_table_value content ~path ~key ~value:(Some (Bool value))
;;

type nested_edit_error =
  | Invalid_document
  | Unclosed_nested_value of unclosed_value
  | Unreachable_table

let nested_edit_error_message = function
  | Invalid_document -> "the TOML document does not parse"
  | Unclosed_nested_value value -> unclosed_value_message value
  | Unreachable_table -> "the TOML edit cannot reach the requested key"
;;

let rec relative prefix path =
  match prefix, path with
  | [], rest -> Some rest
  | first :: prefix, next :: path when String.equal first next -> relative prefix path
  | (_ :: _, [] | _ :: _, _ :: _) -> None
;;

type inline_member =
  { key_path : string list
  ; first : int
  ; value_first : int
  ; value_end : int
  ; previous_comma : int option
  ; next_comma : int option
  }

(* The TOML parser confirms which document the edit describes. These spans
   let us change one member without reprinting siblings or their comments. *)
let edit_inline_member statement ~path ~value =
  let length = String.length statement in
  let slice first last = String.sub statement first (last - first) in
  let replace text first last replacement =
    String.sub text 0 first ^ replacement
    ^ String.sub text last (String.length text - last)
  in
  let rec skip_trivia index =
    if index >= length then index
    else match statement.[index] with
      | ' ' | '\t' | '\r' | '\n' -> skip_trivia (index + 1)
      | '#' ->
        (match String.index_from_opt statement index '\n' with
         | None -> length
         | Some next -> skip_trivia (next + 1))
      | _ -> index
  in
  let rec trim_end first last =
    if last <= first then first
    else match statement.[last - 1] with
      | ' ' | '\t' | '\r' | '\n' -> trim_end first (last - 1)
      | _ -> last
  in
  let tokens = ref [] in
  ignore (List.fold_left (fun (offset, state) line ->
    let state = scan_line ~on_inline_token:(fun index depth token ->
      tokens := (offset + index, depth, token) :: !tokens) state line in
    offset + String.length line + 1, state) (0, outside) (String.split_on_char '\n' statement));
  let tokens = List.rev !tokens in
  let members opening depth =
    let rec read first previous_comma equal comment found = function
      | [] -> None
      | (index, current_depth, token) :: rest ->
        if index <= opening || current_depth <> depth then
          read first previous_comma equal comment found rest
        else match token with
        | Equal -> read first previous_comma (Some index) comment found rest
        | Comment ->
          let comment = match equal, comment with
            | Some _, None -> Some index
            | (None, _) | (Some _, Some _) -> comment in
          read first previous_comma equal comment found rest
        | Open_inline -> read first previous_comma equal comment found rest
        | Comma | Close_inline ->
          let member = Option.bind equal (fun equal ->
            let first = skip_trivia first in
            let value_first = skip_trivia (equal + 1) in
            let end_at = Option.value comment ~default:index in
            if first >= equal || value_first >= end_at then None
            else Option.map (fun key_path ->
              { key_path; first; value_first; value_end = trim_end value_first end_at
              ; previous_comma; next_comma = if token = Comma then Some index else None })
              (parse_dotted_key (String.trim (slice first equal)))) in
          let found = match member with Some member -> member :: found | None -> found in
          match token with
          | Close_inline -> Some (index, List.rev found)
          | Comma -> read (index + 1) (Some index) None None found rest
          | Open_inline | Equal | Comment -> None
    in
    read (opening + 1) None None None [] tokens
  in
  let rec edit opening depth path =
    if not (List.mem (opening, depth, Open_inline) tokens) then None
    else Option.bind (members opening (depth + 1)) (fun (closing, fields) ->
      match List.find_map (fun field ->
        Option.map (fun rest -> field, rest) (relative field.key_path path)) fields with
      | Some (field, []) ->
        let edited = match value, field.next_comma, field.previous_comma with
          | Some value, _, _ -> replace statement field.value_first field.value_end value
          | None, Some comma, _ -> replace statement field.first (comma + 1) ""
          | None, None, previous_comma ->
            let without_field = replace statement field.first field.value_end "" in
            (match previous_comma with
             | Some comma -> replace without_field comma (comma + 1) ""
             | None -> without_field)
        in
        Some (edited, field.key_path)
      | Some (field, rest) -> edit field.value_first (depth + 1) rest
      | None when List.exists (fun field -> is_prefix path field.key_path) fields ->
        (* Dotted members already own this table. Appending a new scalar
           here would be invalid even if a later edit removed the parent. *)
        None
      | None ->
        Option.map (fun value ->
          let rec partition prefix = function
            | segment :: (_ :: _ as rest)
              when List.exists (fun field ->
                Option.is_some (relative (prefix @ [segment]) field.key_path)) fields ->
              partition (prefix @ [segment]) rest
            | path -> prefix, path in
          let rec field_value prefix = function
            | [] -> value
            | [leaf] -> render_path (prefix @ [leaf]) ^ " = " ^ value
            | name :: rest ->
              render_path (prefix @ [name]) ^ " = { " ^ field_value [] rest ^ " }" in
          let prefix, remaining = partition [] path in
          let rendered = field_value prefix remaining in
          let edited = match List.rev fields with
          | [] -> replace statement closing closing rendered
          | field :: _ ->
            (match field.next_comma with
             | Some comma -> replace statement (comma + 1) (comma + 1) (" " ^ rendered)
             | None -> replace statement field.value_end field.value_end (", " ^ rendered))
          in
          edited, []) value)
  in
  match key_path_of_line statement, find_assignment_eq statement with
  | Some root, Some equal ->
    (match relative root path with
     | Some (_ :: _ as rest) -> edit (skip_trivia (equal + 1)) 0 rest
     | Some [] | None -> None)
  | None, _ | Some _, None -> None
;;

let canonical_document node =
  let module T = Otoml in
  (* Compare maps without depending on the printer's field order. *)
  let rec ordered = function
    | T.TomlTable fields | T.TomlInlineTable fields -> T.TomlTable (order_fields fields)
    | T.TomlArray values -> T.TomlArray (List.map ordered values)
    | T.TomlTableArray values -> T.TomlTableArray (List.map ordered values)
    | (T.TomlString _ | T.TomlInteger _ | T.TomlFloat _ | T.TomlBoolean _ | T.TomlOffsetDateTime _ | T.TomlLocalDateTime _ | T.TomlLocalDate _ | T.TomlLocalTime _) as value -> value
  and order_fields fields = List.map (fun (key, value) -> key, ordered value) fields
    |> List.sort (fun (left, _) (right, _) -> String.compare left right) in
  ordered node
;;

(* Otoml.update_result retains an empty parent even if its only source
   declaration was the dotted key just removed. Drop only implicit parents
   before the next edit. A header or an inline literal still owns its table. *)
let remove_implicit_parents lines doc ~path ~declaration =
  let rec prune doc parents field =
    match parents, field with
    | _ :: parent, _ :: (_ :: _ as rest) ->
      let path = List.rev parents in
      let current = Otoml.find_opt doc Fun.id path in
      if (current = Some (Otoml.TomlTable []) || current = Some (Otoml.TomlInlineTable []))
         && Option.is_none (find_structural_index (is_table ~path:(render_path path)) lines)
      then
        let* doc = Otoml.update_result doc path None |> Result.map_error (fun _ -> Unreachable_table) in
        prune doc parent rest
      else Ok doc
    | [], _ | _, ([] | [ _ ]) -> Ok doc
  in
  prune doc (List.rev path) (List.rev declaration)
;;

(* Prefer an existing assignment, including one inside an inline table.
   A table the document does not have gets a section of its own, at the end.
   One that only dotted keys declare cannot have a section: it is extended
   from its nearest parent section. *)
let rewrite_nested lines ~doc ~path ~key ~value ~keep_list_comments =
  let insert ancestor =
    match value with
    | None -> Error Unreachable_table
    | Some _ when Option.is_some (Otoml.find_opt doc Fun.id (path @ [ key ])) ->
      (* A table held by a header or by its children is not a scalar. *)
      Error Unreachable_table
    | Some text ->
      let assignment keys = render_path keys ^ " = " ^ text in
      if Option.is_none (Otoml.find_opt doc Fun.id path) then
        append_table_section lines ~table:path ~key
          ~section:[ "[" ^ render_path path ^ "]"; assignment [ key ] ]
        |> Result.map_error (fun _ -> Unreachable_table)
      else
        match relative ancestor path with
        | None -> Error Unreachable_table
        | Some rest ->
          let line = assignment (rest @ [ key ]) in
          if ancestor = [] then Ok (line :: lines)
          else
            update_table_lines lines ~path:(render_path ancestor)
              ~on_missing:(fun _ -> Error Unreachable_table)
              ~edit:(fun ~lines:_ body -> Ok (insert_into_section body [ line ]))
  in
  let rec assignments context ancestor before = function
    | [] -> Result.map (fun lines -> lines, []) (insert ancestor)
    | line :: rest ->
      match header_of_line line with
      | Some (Table section) ->
        let remaining = relative section path in
        let ancestor =
          if Option.is_some remaining && List.length section > List.length ancestor
          then section else ancestor
        in
        assignments remaining ancestor (line :: before) rest
      | Some (Table_array _) -> assignments None ancestor (line :: before) rest
      | None ->
        let continuation, tail = split_value ~opening:line rest in
        let block = line :: continuation in
        let next () = assignments context ancestor (List.rev_append block before) tail in
        let replace declaration replacement =
          Ok (List.rev_append before (replacement @ tail), declaration)
        in
        match context with
        | None -> next ()
        | Some remaining ->
          match key_path_of_line line with
          | None -> next ()
          | Some source_key ->
            let target = remaining @ [ key ] in
            match relative source_key target with
            | None -> next ()
            | Some [] ->
              let replacement = match value with
                | None -> []
                | Some text ->
                  let notes = if keep_list_comments then inside_list_comments line continuation else [] in
                  notes @ [ render_path target ^ " = " ^ text
                            ^ trailing_comment_of_span ~opening:line ~extra_lines:continuation ]
              in
              replace source_key replacement
            | Some (_ :: _) ->
              let statement = String.concat "\n" block in
              match edit_inline_member statement ~path:target ~value with
              | Some (edited, declaration) -> replace declaration (String.split_on_char '\n' edited)
              | None -> Error Unreachable_table
  in
  assignments (Some path) [] [] lines
;;

(* TOML normalizes NaNs, but signed zero is observable, including inside
   an array or an inline table. The usual [compare] equates both zeros. *)
let rec same_value left right =
  let open Otoml in
  match left, right with
  | TomlFloat x, TomlFloat y ->
    (Float.is_nan x && Float.is_nan y) || Int64.equal (Int64.bits_of_float x) (Int64.bits_of_float y)
  | TomlArray xs, TomlArray ys | TomlTableArray xs, TomlTableArray ys ->
    List.equal same_value xs ys
  | TomlTable xs, TomlTable ys | TomlInlineTable xs, TomlInlineTable ys ->
    List.equal (fun (a, x) (b, y) -> String.equal a b && same_value x y) xs ys
  | (TomlFloat _ | TomlArray _ | TomlTableArray _ | TomlTable _ | TomlInlineTable _), _ -> false
  | (TomlBoolean _ | TomlInteger _ | TomlString _ | TomlOffsetDateTime _
    | TomlLocalDateTime _ | TomlLocalDate _ | TomlLocalTime _), _ -> left = right
;;

(* Render assignment values recursively. Otoml's default float printer rounds
   to two decimal places, including inside arrays and inline tables. *)
let rec assignment_value_text value =
  let open Otoml in
  let rec render_list render acc = function
    | [] -> Ok (String.concat ", " (List.rev acc))
    | item :: rest ->
      let* text = render item in
      render_list render (text :: acc) rest
  in
  match value with
  | TomlString text -> Ok (basic_string text)
  | TomlBoolean flag -> Ok (string_of_bool flag)
  | TomlInteger n -> Ok (string_of_int n)
  | TomlFloat v -> Ok (float_text v)
  | TomlArray xs ->
    let* items = render_list assignment_value_text [] xs in
    Ok ("[" ^ items ^ "]")
  | TomlInlineTable [] -> Ok "{}"
  | TomlInlineTable fields ->
    let field (key, value) =
      let* text = assignment_value_text value in
      Ok (render_key key ^ " = " ^ text)
    in
    let* items = render_list field [] fields in
    Ok ("{ " ^ items ^ " }")
  | TomlOffsetDateTime text | TomlLocalDateTime text | TomlLocalDate text | TomlLocalTime text ->
    (* Temporal payloads are strings in Otoml. A malformed one must never
       reach the scanner, even when a later edit overwrites this key. *)
    (match parse_for_edit ("v = " ^ text) with
     | Ok parsed when same_value (TomlTable [ "v", value ]) parsed -> Ok text
     | Ok _ | Error _ -> Error Unreachable_table)
  | TomlTable _ | TomlTableArray _ -> Error Unreachable_table
;;

(* Otoml specifies the value-level update. The source edit preserves
   comments and layout. Compare the complete result once after all edits. *)
let edit_nested_fields content ~required edits =
  let open Otoml in
  let lines, trailing_newline = split_lines content in
  let* original =
    match find_unclosed_value lines with
    | Some unclosed -> Error (Unclosed_nested_value unclosed)
    | None ->
      parse_for_edit content |> Result.map_error (fun _ -> Invalid_document)
  in
  let* () =
    match required with
    | None -> Ok ()
    | Some base ->
      match find_opt original Fun.id base with
      | Some (TomlTable _ | TomlInlineTable _) -> Ok ()
      | None | Some (TomlString _ | TomlInteger _ | TomlFloat _ | TomlBoolean _
         | TomlOffsetDateTime _ | TomlLocalDateTime _ | TomlLocalDate _ | TomlLocalTime _
         | TomlArray _ | TomlTableArray _) -> Error Unreachable_table
  in
  let rec apply doc source = function
    | [] when source == lines -> Ok content
    | [] ->
      let candidate = join_lines source ~trailing_newline in
      (match parse_for_edit candidate with
       | Ok actual when same_value (canonical_document actual) (canonical_document doc) -> Ok candidate
       | Ok _ | Error _ -> Error Unreachable_table)
    | (path, key, change) :: rest ->
      let target = path @ [ key ] in
      let* value = match change with
        | None -> Ok None
        | Some exact -> Result.map Option.some (assignment_value_text exact)
      in
      if Option.equal same_value (find_opt doc Fun.id target) change then
        apply doc source rest
      else
        let* expected =
          update_result doc target change |> Result.map_error (fun _ -> Unreachable_table)
        in
        (* As for [String_list]: a note on a name outlives the line it was on. *)
        let keep_list_comments = match change with
          | Some (TomlArray items) -> List.for_all (fun item -> Option.is_some (get_opt (fun item -> get_string item) item)) items
          | None | Some (TomlString _ | TomlInteger _ | TomlFloat _ | TomlBoolean _ | TomlOffsetDateTime _
             | TomlLocalDateTime _ | TomlLocalDate _ | TomlLocalTime _ | TomlTable _ | TomlInlineTable _
             | TomlTableArray _) -> false in
        let* source, declaration = rewrite_nested source ~doc ~path ~key ~value ~keep_list_comments in
        let* expected = match change with
          | None -> remove_implicit_parents source expected ~path ~declaration
          | Some _ -> Ok expected
        in
        apply expected source rest
  in
  apply original lines edits
;;

let edit_nested_values content edits =
  let module T = Otoml in
  let rec exact = function
    | String x -> T.TomlString x
    | Int x -> T.TomlInteger x
    | Float x -> T.TomlFloat x
    | Bool x -> T.TomlBoolean x
    | String_list xs -> T.TomlArray (List.map (fun x -> T.TomlString x) xs)
    | Inline_table pairs ->
      T.TomlInlineTable (List.map (fun (k, v) -> k, exact v) pairs) in
  edit_nested_fields content ~required:None
    (List.map (fun (path, key, value) -> path, key, Option.map exact value) edits)
;;

let edit_nested_scalar content ~path ~key ~value = edit_nested_values content [ path, key, value ]

let edit_fields_in_table content ~table fields =
  let path_of field = Option.to_result ~none:Unreachable_table (key_path_of_string field) in
  let rec collect base acc = function
    | [] -> edit_nested_fields content ~required:(Some base) (List.rev acc)
    | (field, value) :: rest ->
      let* segments = path_of field in
      match List.rev segments with
      | [] -> Error Unreachable_table
      | key :: parents ->
        collect base ((base @ List.rev parents, key, value) :: acc) rest
  in
  let* base = path_of table in
  collect base [] fields
;;

let edit_table_float content ~path ~key ~value =
  edit_table_value content ~path ~key ~value:(Some (Float value))
;;

(* Replace (or append) a multi-line array inside a section. An existing
   single-line array collapses to the multi-line form; comments between array
   elements are not preserved (elements are data). Comments
   outside the value are untouched.

   The span ends where the scanner says the value closes, rather than at the
   first closing bracket outside a comment: a bracket can also sit inside a
   string element. *)
let replace_or_append_multiline_array section_lines ~table ~headers ~key ~block =
  let append_comment comment lines =
    if String.equal comment "" then lines
    else
      match List.rev lines with
      | [] -> lines
      | last :: rev_rest -> List.rev ((last ^ comment) :: rev_rest)
  in
  match key_in_body ~table ~headers ~key section_lines with
  | Not_held -> Ok (insert_into_section section_lines block)
  | Held_as_table -> Error (held_as_table ~table ~key)
  | Assigned_at index ->
    let before, from_key = split_at index section_lines in
    (match from_key with
     | [] -> Ok (before @ block)
     | opening :: rest ->
       let extra_lines, after = split_value ~opening rest in
       let comment = trailing_comment_of_span ~opening ~extra_lines in
       Ok (before @ append_comment comment block @ after))
;;

let edit_table_elements content ~path ~key elements =
  let table = path_segments path in
  let block = multiline_array_lines ~key elements in
  let append_table lines =
    append_table_section lines ~table ~key ~section:(Printf.sprintf "[%s]" path :: block)
  in
  with_table content ~path ~on_missing:append_table ~edit:(fun ~lines section ->
    replace_or_append_multiline_array section ~table ~headers:lines ~key ~block)
;;

let edit_table_multiline_array content ~path ~key ~values =
  edit_table_elements content ~path ~key (List.map basic_string values)
;;

let row_text fields =
  "{ " ^ String.concat ", " (List.map (fun (key, value) -> value_line ~key ~value) fields) ^ " }"
;;

let edit_table_rows content ~path ~key ~rows =
  edit_table_elements content ~path ~key (List.map row_text rows)
;;

let edit_table_row content ~path ~key ~row =
  edit_table_text content ~path ~key ~value:(Option.map row_text row)
;;

(* ── array-of-tables entries ───────────────────────────────────────────── *)

(* Endpoint lists are array-of-tables: [\[\[voice.tts.endpoints\]\]] repeated,
   each entry naming itself with an [id]. The scalar editors above address a
   table by path, which cannot separate one repeated entry from the next, so
   entries are addressed by the value of an identifying key instead. *)

type entry_error =
  | Inline_key_at_path of string
  | Standard_table_at_path of string
  | Entry_refused of refusal

let entry_error_message = function
  | Inline_key_at_path path ->
    Printf.sprintf
      "%s is already assigned as a key in its parent table, so an entry cannot be \
       added under it: the file would refuse to load with \"table is duplicated by an \
       array of tables\""
      path
  | Standard_table_at_path path ->
    Printf.sprintf
      "%s already exists as a standard table, so an entry cannot be added under it: \
       the two spellings cannot both describe one path"
      path
  | Entry_refused refusal -> refusal_message refusal
;;

let is_table_array ~path line =
  match header_of_line (Printf.sprintf "[[%s]]" path), header_of_line line with
  | Some expected, Some found -> equal_header expected found
  | Some _, None | None, Some _ | None, None -> false
;;

(* A table opened below an entry and named under its path belongs to that entry:
   [\[a.b.headers\]] after [\[\[a.b\]\]] is that entry's headers table. Ending
   the entry at it costs both ways -- removing the entry would leave the
   sub-table behind, which the loader refuses outright, and appending a new
   entry would slot it above the sub-table, which loads cleanly and silently
   hands one entry's sub-table to another. *)
let is_entry_sub_table ~segments line =
  match header_of_line line with
  | Some (Table found) | Some (Table_array found) ->
    List.length found > List.length segments && is_prefix segments found
  | None -> false
;;

(* An entry body runs from just after its header to the next table header that
   is not one of its own sub-tables. *)
let split_entry_body ~segments lines =
  let ends line = is_table_header line && not (is_entry_sub_table ~segments line) in
  match find_structural_index ends lines with
  | None -> lines, []
  | Some next -> split_at next lines
;;

(* The value of a [key = value] line when it is a string, read by the same
   grammar as the headers so a quoted key, an escape, or a trailing comment is
   read here the way the loader reads it. *)
let string_value_of_line line =
  match Otoml_strings.parse (String.trim line) with
  | Ok (Otoml.TomlTable [ (_key, Otoml.TomlString value) ]) -> Some value
  | Ok (Otoml.TomlString _) | Error _ | Ok (Otoml.TomlInteger _) | Ok (Otoml.TomlFloat _)
  | Ok (Otoml.TomlBoolean _) | Ok (Otoml.TomlOffsetDateTime _) | Ok (Otoml.TomlLocalDateTime _)
  | Ok (Otoml.TomlLocalDate _) | Ok (Otoml.TomlLocalTime _) | Ok (Otoml.TomlArray _)
  | Ok (Otoml.TomlTable _) | Ok (Otoml.TomlInlineTable _) | Ok (Otoml.TomlTableArray _) -> None
;;

let entry_id ~id_key body =
  match find_structural_index (has_key ~key:id_key) body with
  | None -> None
  | Some index ->
    (match snd (split_at index body) with
     | line :: _ -> string_value_of_line line
     | [] -> None)
;;

let entry_has_id ~id_key ~id body =
  match entry_id ~id_key body with
  | Some found -> String.equal found id
  | None -> false
;;

let table_array_entry_ids content ~path ~id_key =
  let lines, _trailing = split_lines content in
  let segments = path_segments path in
  let rec loop acc state = function
    | [] -> List.rev acc
    | line :: rest when is_structural state && is_table_array ~path line ->
      let body, after = split_entry_body ~segments rest in
      let acc =
        match entry_id ~id_key body with
        | Some id -> id :: acc
        | None -> acc
      in
      loop acc outside after
    | line :: rest -> loop acc (scan_line state line) rest
  in
  loop [] outside lines
;;

let trailing_blank_count lines =
  let rec loop count = function
    | line :: rest when String.equal (String.trim line) "" -> loop (count + 1) rest
    | _ :: _ | [] -> count
  in
  loop 0 (List.rev lines)
;;

(* The tail of an entry body that documents what comes after it: a comment block
   sitting just above the next header, plus the blanks between it and this
   entry. A comment directly above a header describes that header, so an entry
   appended below it would inherit a description written for something else, and
   removing an entry would take that description with it.

   Counted only when a comment is actually there. Trailing blanks alone belong
   to the entry -- they are what separates it from the next -- and treating them
   as detached would leave one behind on every add/remove round trip. *)
let trailing_documentation_count lines =
  let rec scan count saw_comment = function
    | line :: rest ->
      let trimmed = String.trim line in
      if String.equal trimmed ""
      then scan (count + 1) saw_comment rest
      else if Char.equal trimmed.[0] '#'
      then scan (count + 1) true rest
      else if saw_comment
      then count
      else 0
    | [] -> if saw_comment then count else 0
  in
  scan 0 false (List.rev lines)
;;

(* Insert [block] after the last [\[\[path\]\]] entry: past the blank lines that
   trail it, but before any comment block documenting the next header. Then
   repeat the trailing blanks below the new entry.

   The separator goes below rather than above so that adding an entry and
   removing it again restores the file byte-for-byte:
   {!remove_table_array_entry} takes an entry's trailing blanks with it, so an
   entry whose blanks sat above it would leave one behind on every round trip.

   With no entry present the block goes at the end of the file, separated by one
   blank line. *)
let append_table_array_entry lines ~segments ~path ~block =
  let rec last_entry_end index best state = function
    | [] -> best
    | line :: rest when is_structural state && is_table_array ~path line ->
      let body, after = split_entry_body ~segments rest in
      let after_index = index + 1 + List.length body in
      let insert_at = after_index - trailing_documentation_count body in
      last_entry_end after_index (Some (insert_at, trailing_blank_count body)) outside after
    | line :: rest -> last_entry_end (index + 1) best (scan_line state line) rest
  in
  match last_entry_end 0 None outside lines with
  | Some (insert_at, blanks) ->
    let before, after = split_at insert_at lines in
    before @ block @ List.init blanks (fun _ -> "") @ after
  | None ->
    (match List.rev lines with
     | [] -> block
     | last :: _ when String.equal (String.trim last) "" -> lines @ block
     | _ :: _ -> lines @ ("" :: block))
;;

let inline_key_at_path lines ~segments =
  match List.rev segments with
  | [] -> false
  | [ key ] ->
    let body =
      match find_structural_index is_table_header lines with
      | None -> lines
      | Some next -> fst (split_at next lines)
    in
    Option.is_some (find_structural_index (has_key ~key) body)
  | key :: reversed_parent ->
    let parent = List.rev reversed_parent in
    let parent_header line =
      match header_of_line line with
      | Some (Table found) -> List.equal String.equal found parent
      | Some (Table_array _) | None -> false
    in
    (match find_structural_index parent_header lines with
     | None -> false
     | Some index ->
       (match snd (split_at index lines) with
        | [] -> false
        | _header :: after ->
          let body =
            match find_structural_index is_table_header after with
            | None -> after
            | Some next -> fst (split_at next after)
          in
          Option.is_some (find_structural_index (has_key ~key) body)))
;;

(* The path a new [\[\[a.b\]\]] would open must not already exist in another
   shape. A key [b] in table [a] -- which is how an empty endpoint list is
   spelled today -- or a standard table [\[a.b\]] both make the file refuse to
   load, and a line editor cannot merge two shapes into one. *)
let path_conflict lines ~path =
  let segments = path_segments path in
  let standard_table line =
    match header_of_line line with
    | Some (Table found) -> List.equal String.equal found segments
    | Some (Table_array _) | None -> false
  in
  if Option.is_some (find_structural_index standard_table lines)
  then Some (Standard_table_at_path path)
  else if inline_key_at_path lines ~segments
  then Some (Inline_key_at_path path)
  else None
;;

(* Nested tables belong to an entry for removal and insertion, but their keys
   do not belong to the entry's direct fields. Inserting a missing endpoint
   model after its agent_voices header changes the agent map; removing model
   there deletes a keeper named model. *)
let set_entry_fields ~segments body fields =
  let direct, nested =
    match find_structural_index is_table_header body with
    | None -> body, []
    | Some first_header -> split_at first_header body
  in
  let* updated =
    List.fold_left
      (fun body (key, value) ->
        let* body = body in
        match value with
        | Some value -> replace_or_append_value body ~table:segments ~headers:nested ~key ~value
        | None -> remove_key body ~table:segments ~headers:nested ~key)
      (Ok direct)
      fields
  in
  Ok (updated @ nested)
;;

let upsert_table_array_entry content ~path ~id_key ~id ~fields =
  let refused result = Result.map_error (fun refusal -> Entry_refused refusal) result in
  let* lines, _trailing = refused (readable_lines content) in
  match path_conflict lines ~path with
  | Some error -> Error error
  | None ->
    let segments = path_segments path in
    (* [id] is the entry's identity; a second spelling of it in [fields] could
       disagree with the entry this call just addressed. *)
    let fields = List.filter (fun (key, _) -> not (String.equal key id_key)) fields in
    let rec edit acc found state = function
      | [] -> Ok (List.rev acc, found)
      | line :: rest when is_structural state && is_table_array ~path line ->
        let body, after = split_entry_body ~segments rest in
        let* body, found =
          if entry_has_id ~id_key ~id body
          then Result.map (fun body -> body, true) (set_entry_fields ~segments body fields)
          else Ok (body, found)
        in
        edit (List.rev_append body (line :: acc)) found outside after
      | line :: rest -> edit (line :: acc) found (scan_line state line) rest
    in
    let* edited, found = refused (edit [] false outside lines) in
    let updated =
      if found
      then edited
      else (
        let block =
          Printf.sprintf "[[%s]]" path
          :: value_line ~key:id_key ~value:(String id)
          :: List.filter_map
               (fun (key, value) -> Option.map (fun value -> value_line ~key ~value) value)
               fields
        in
        append_table_array_entry edited ~segments ~path ~block)
    in
    Ok (join_lines updated ~trailing_newline:true)
;;

(* The lines of a removed body that stay: a comment block documenting the next
   header is not the removed table's to take. *)
let documentation_of_next_header body =
  let documented = trailing_documentation_count body in
  snd (split_at (List.length body - documented) body)
;;

(* Put [change ~segments header body] in place of the entry that [path] counts
   its way to. [None] when no header opens it, or when [change] gives none. *)
let at_entry lines ~path change =
  let opens segments line =
    match header_of_line line with
    | Some (Table_array found) -> List.equal String.equal found segments
    | Some (Table _) | None -> false
  in
  (* [lines] are those of the entry that holds the next array of [path]. *)
  let rec within segments lines = function
    | [] -> Ok None
    | (key, position) :: path ->
      let segments = segments @ [ key ] in
      let rec seek before position lines =
        match find_structural_index (opens segments) lines with
        | None -> Ok None
        | Some index ->
          let passed, rest = split_at index lines in
          (match rest with
           | [] -> Ok None
           | header :: rest ->
             let body, after = split_entry_body ~segments rest in
             if position > 0
             then seek (before @ passed @ (header :: body)) (position - 1) after
             else
               let* entry =
                 match path with
                 | [] -> change ~segments header body
                 | _ :: _ -> Result.map (Option.map (List.cons header)) (within segments body path)
               in
               Ok (Option.map (fun entry -> before @ passed @ entry @ after) entry))
      in
      seek [] position lines
  in
  within [] lines path
;;

let edit_entry_at content ~path fields =
  let* lines, trailing_newline = readable_lines content in
  let change ~segments header body =
    let* body = set_entry_fields ~segments body fields in
    Ok (Some (header :: body))
  in
  Result.map (Option.map (join_lines ~trailing_newline)) (at_entry lines ~path change)
;;

let remove_entry_at content ~path =
  let* lines, _trailing = readable_lines content in
  let change ~segments:_ _header body = Ok (Some (documentation_of_next_header body)) in
  Result.map (Option.map (join_lines ~trailing_newline:true)) (at_entry lines ~path change)
;;

let add_entry_at content ~path ~key fields =
  let* lines, _trailing = readable_lines content in
  let add ~segments lines =
    let segments = segments @ [ key ] in
    let path = render_path segments in
    let direct =
      match find_structural_index is_table_header lines with
      | None -> lines
      | Some first_header -> fst (split_at first_header lines)
    in
    if Option.is_some (find_structural_index (has_key ~key) direct)
    then None
    else (
      let documented = trailing_documentation_count lines in
      let own, next = split_at (List.length lines - documented) lines in
      let block =
        Printf.sprintf "[[%s]]" path
        :: List.map (fun (key, value) -> value_line ~key ~value) fields
      in
      Some (append_table_array_entry own ~segments ~path ~block @ next))
  in
  let* edited =
    match path with
    | [] -> Ok (add ~segments:[] lines)
    | _ :: _ ->
      at_entry lines ~path (fun ~segments header body ->
        Ok (Option.map (List.cons header) (add ~segments body)))
  in
  Ok (Option.map (join_lines ~trailing_newline:true) edited)
;;

let remove_table_array_entry content ~path ~id_key ~id =
  let* lines, _trailing = readable_lines content in
  let segments = path_segments path in
  let rec loop acc state = function
    | [] -> List.rev acc
    | line :: rest when is_structural state && is_table_array ~path line ->
      let body, after = split_entry_body ~segments rest in
      if entry_has_id ~id_key ~id body
      then
        loop (List.rev_append (documentation_of_next_header body) acc) outside after
      else loop (List.rev_append body (line :: acc)) outside after
    | line :: rest -> loop (line :: acc) (scan_line state line) rest
  in
  Ok (join_lines (loop [] outside lines) ~trailing_newline:true)
;;

type table_removal =
  | Table_removed of string
  | Table_absent
  | Table_removal_refused of refusal

(* Whether a header was matched is decided while walking the lines, not by
   comparing the result with the input: the join adds a final newline the input
   may not have had, so a file without one would read as edited when nothing
   was removed. *)
let remove_table content ~path =
  match readable_lines content with
  | Error refusal -> Table_removal_refused refusal
  | Ok (lines, _trailing) ->
  let segments = path_segments path in
  let rec loop acc ~removed state = function
    | [] -> List.rev acc, removed
    | line :: rest when is_structural state && is_table ~path line ->
      let body, after = split_entry_body ~segments rest in
      loop
        (List.rev_append (documentation_of_next_header body) acc)
        ~removed:true outside after
    | line :: rest -> loop (line :: acc) ~removed (scan_line state line) rest
  in
  match loop [] ~removed:false outside lines with
  | kept, true -> Table_removed (join_lines kept ~trailing_newline:true)
  | _, false -> Table_absent
;;

type table_rename =
  | Table_renamed of string
  | Table_rename_absent
  | Table_rename_conflict
  | Table_rename_refused of refusal

(* Rename one standard table's header, leaving its body and the comments
   around it and behind it where they are. Only the path in the header line
   changes, so a rename cannot reorder or reformat what the table holds --
   which is what makes it safe to apply beside other edits of the same file in
   one write.

   The walk is the one {!remove_table} does, for the same reason: a header
   inside a multi-line string is not a header, and [is_structural] is what
   tells them apart. A file that already declares [to_path] is refused rather
   than left with the name twice, which would fail the whole load. A file that
   declares [path] twice does not parse, so {!readable_lines} refuses it before
   the walk. *)
let rename_table content ~path ~to_path =
  match readable_lines content with
  | Error refusal -> Table_rename_refused refusal
  | Ok (lines, _trailing) ->
  let renamed_header = Printf.sprintf "[%s]" to_path in
  let to_segments = path_segments to_path in
  let rec loop acc ~renamed ~other_conflict state = function
    | [] -> List.rev acc, renamed, other_conflict
    | line :: rest when is_structural state && is_table ~path line ->
      let comment = Option.value (header_trailing_comment line) ~default:"" in
      loop ((renamed_header ^ comment) :: acc) ~renamed:true ~other_conflict
        (scan_line state line) rest
    | line :: rest ->
      let other_conflict =
        other_conflict
        || (is_structural state
            && (is_table ~path:to_path line || is_table_array ~path:to_path line))
      in
      loop (line :: acc) ~renamed ~other_conflict (scan_line state line) rest
  in
  match loop [] ~renamed:false ~other_conflict:false outside lines with
  | _, false, _ -> Table_rename_absent
  | _, true, other_conflict
    when other_conflict || inline_key_at_path lines ~segments:to_segments ->
    Table_rename_conflict
  | kept, true, _ -> Table_renamed (join_lines kept ~trailing_newline:true)
;;
