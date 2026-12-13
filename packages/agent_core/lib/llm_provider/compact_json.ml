(* Ask Yojson for the spelling of each escape, including DEL and the
   short forms. An empty entry means to keep the source byte verbatim. *)
let escapes =
  Array.init 256 (fun code ->
    let quoted = Yojson.Safe.to_string (`String (String.make 1 (Char.chr code))) in
    if String.length quoted = 3 && Char.code quoted.[1] = code then ""
    else String.sub quoted 1 (String.length quoted - 2))
;;

(* A subtraction marks the high bit of bytes below the threshold.
   Borrow can also mark a later byte, but never precedes the first match.
   We consume only that first match and restart after it. Read little-endian
   so the first source byte is always the least significant byte. *)
let[@inline always] below bytes threshold =
  Int64.(logand (sub bytes threshold) (lognot bytes))

let[@inline always] matches bytes pattern =
  below (Int64.logxor bytes pattern) 0x0101010101010101L

(* Look for a control byte below 0x20, a quote, a backslash or DEL. *)
let[@inline always] first_escape bytes =
  let open Int64 in
  let mask =
    logand 0x8080808080808080L
      (logor
         (logor (below bytes 0x2020202020202020L) (matches bytes 0x2222222222222222L))
         (logor (matches bytes 0x5c5c5c5c5c5c5c5cL) (matches bytes 0x7f7f7f7f7f7f7f7fL)))
  in
  if mask = 0L then 8
  else if Sys.word_size = 64 then
    (* The eight flags fit in 57 bits after shifting. Avoid boxing an
       int64 at the call to trailing_zeros on native 64-bit runtimes. *)
    Int.trailing_zeros (to_int (shift_right_logical mask 7)) lsr 3
  else trailing_zeros mask lsr 3
;;

let rec next_escape_before s len i =
  if i <= len - 8 then (
    let skip = first_escape (String.get_int64_le s i) in
    if skip = 8 then next_escape_before s len (i + 8) else i + skip)
  else if i = len || String.length escapes.(Char.code s.[i]) > 0 then i
  else next_escape_before s len (i + 1)
;;

let next_escape s i = next_escape_before s (String.length s) i

let rec copy buffer s start =
  let stop = next_escape s start in
  if start < stop then Buffer.add_substring buffer s start (stop - start);
  if stop < String.length s then (
    Buffer.add_string buffer escapes.(Char.code s.[stop]);
    copy buffer s (stop + 1))
;;

(* The same escape positions determine the output size. Each escape
   replaces one input byte. The rest of the string stays verbatim. *)
let rec escaped_length s start length =
  let stop = next_escape s start in
  if stop = String.length s then length
  else
    let replacement = escapes.(Char.code s.[stop]) in
    escaped_length s (stop + 1) (length + String.length replacement - 1)
;;

let rec write emit_text buffer (json : Yojson.Safe.t) =
  match json with
  | `String s when String.length s >= 8 ->
    Buffer.add_char buffer '"';
    emit_text buffer s;
    Buffer.add_char buffer '"'
  | `Assoc fields ->
    Buffer.add_char buffer '{';
    write_fields emit_text buffer fields;
    Buffer.add_char buffer '}'
  | `List values ->
    Buffer.add_char buffer '[';
    write_items emit_text buffer values;
    Buffer.add_char buffer ']'
  | `Int x -> Yojson.Safe.write_int buffer x
  | `String _ | `Null | `Bool _ | `Intlit _ | `Float _ ->
    Yojson.Safe.write_json buffer json

and write_fields emit_text buffer = function
  | [] -> ()
  | (key, value) :: rest ->
    Yojson.Safe.write_string buffer key;
    Buffer.add_char buffer ':';
    write emit_text buffer value;
    (match rest with
     | [] -> ()
     | _ :: _ ->
       Buffer.add_char buffer ',';
       write_fields emit_text buffer rest)

and write_items emit_text buffer = function
  | [] -> ()
  | value :: rest ->
    write emit_text buffer value;
    (match rest with
     | [] -> ()
     | _ :: _ ->
       Buffer.add_char buffer ',';
       write_items emit_text buffer rest)
;;

let encode json =
  let buffer = Buffer.create 256 in
  write (fun dst s -> copy dst s 0) buffer json;
  Buffer.contents buffer
;;

(* If an installed Yojson changes which bytes need escaping, let that
   version write the entire tree. Only the low byte can give a hit at 0. *)
let supports_escapes =
  let rec check code =
    code = Array.length escapes
    || (Bool.equal (first_escape (Int64.of_int code) = 0) (escapes.(code) <> "")
        && check (code + 1))
  in
  check 0
;;

let to_string =
  if supports_escapes then encode else fun json -> Yojson.Safe.to_string json
;;

let byte_length json =
  if not supports_escapes then String.length (Yojson.Safe.to_string json)
  else (
    let framing = Buffer.create 256 in
    let omitted = ref 0 in
    let add_length length =
      if length > Sys.max_string_length - !omitted then
        failwith "Compact_json.byte_length: encoded string too long";
      omitted := !omitted + length
    in
    let count _buffer s = add_length (escaped_length s 0 (String.length s)) in
    write count framing json;
    add_length (Buffer.length framing);
    !omitted)
;;

(* Invert only the two-byte escapes emitted by this Yojson version. Its
   lexer handles everything else, including Unicode and surrogate pairs. *)
let short_escapes =
  let table = Array.make 256 None in
  Array.iteri
    (fun code escaped ->
      if String.length escaped = 2 && escaped.[0] = '\\' then
        table.(Char.code escaped.[1]) <- Some (Char.chr code))
    escapes;
  table
;;

let read_string s off limit (state : Yojson.lexer_state) (lexer : Lexing.lexbuf) =
  let start = off + lexer.lex_curr_pos + 1 in
  let stop = next_escape_before s limit start in
  if stop < limit && s.[stop] = '"' then (
    lexer.lex_curr_pos <- stop + 1 - off;
    String.sub s start (stop - start))
  else (
    (* This lexer's buffer is a private copy of the slice. Each short
       escape consumes two bytes and emits one, so the write cursor can
       never overtake the input. The prefix before [stop] is in place.
       Only hand the decoded prefix to Yojson for a longer escape or an
       unusual byte. The returned string must not retain the slice. *)
    let buffer = lexer.lex_buffer in
    let base = start - off in
    let resume dst i =
      Buffer.clear state.buf;
      Buffer.add_subbytes state.buf buffer base (dst - base);
      lexer.lex_curr_pos <- i - off;
      Yojson.Safe.finish_string state lexer
    in
    let rec finish dst last =
      if last = limit then resume dst last
      else
        match s.[last] with
        | '"' ->
          lexer.lex_curr_pos <- last + 1 - off;
          Bytes.sub_string buffer base (dst - base)
        | '\\' when last + 1 < limit ->
          (match short_escapes.(Char.code s.[last + 1]) with
           | None -> resume dst last
           | Some c ->
             Bytes.set buffer dst c;
             let first = last + 2 in
             let stop = next_escape_before s limit first in
             let run = stop - first in
             if run > 0 then String.blit s first buffer (dst + 1) run;
             finish (dst + 1 + run) stop)
        | _ -> resume dst last
    in
    finish (stop - off) stop)
;;

let lexer_for buffer =
  let lexer = Lexing.from_string "" in
  lexer.lex_buffer <- buffer;
  lexer.lex_buffer_len <- Bytes.length buffer;
  lexer
;;

(* Fresh positions and lexer state, from the original bytes.
   The empty-input case mirrors [Yojson.Safe.from_string]. *)
let replay buffer =
  try Yojson.Safe.from_lexbuf (Yojson.init_lexer ()) (lexer_for buffer) with
  | Yojson.End_of_input -> raise (Yojson.Json_error "Blank input data")
;;

(* Skip the lexer's repeated punctuation and whitespace calls on compact
   objects and arrays. Yojson still owns whitespace, comments, non-string
   scalars and unquoted field names. A non-matching separator asks the
   ordinary reader to decide the result from the original slice. *)
module Reader = struct
  type t =
    { text : string
    ; off : int
    ; limit : int
    ; state : Yojson.lexer_state
    ; lexer : Lexing.lexbuf
    }

  exception Replay

  let peek t =
    let i = t.off + t.lexer.lex_curr_pos in
    if i >= t.limit then raise_notrace Replay;
    t.text.[i]
  ;;

  let token t =
    match peek t with
    | ' ' | '\t' | '\r' | '\n' | '/' ->
      Yojson.Safe.read_space t.state t.lexer;
      peek t
    | c -> c
  ;;

  let advance t = t.lexer.lex_curr_pos <- t.lexer.lex_curr_pos + 1
  let quoted t = read_string t.text t.off t.limit t.state t.lexer

  let rec value t : Yojson.Safe.t =
    match token t with
    | '"' -> `String (quoted t)
    | '{' ->
      advance t;
      if token t = '}' then (advance t; `Assoc []) else fields t []
    | '[' ->
      advance t;
      if token t = ']' then (advance t; `List []) else items t []
    | _ -> Yojson.Safe.read_t t.state t.lexer

  and items t rev =
    let rev = value t :: rev in
    match token t with
    | ']' -> advance t; `List (List.rev rev)
    | ',' -> advance t; items t rev
    | _ -> raise_notrace Replay

  and fields t rev =
    let name = if token t = '"' then quoted t else Yojson.Safe.read_ident t.state t.lexer in
    if token t <> ':' then raise_notrace Replay;
    advance t;
    let rev = (name, value t) :: rev in
    match token t with
    | '}' -> advance t; `Assoc (List.rev rev)
    | ',' -> advance t; fields t rev
    | _ -> raise_notrace Replay
  ;;
end

(* Each lexer owns a copy of exactly the slice. Its positions are relative
   to [off], while the string scanner uses absolute positions. *)
let from_substring s ~off ~len =
  if off < 0 || len < 0 || off > String.length s - len then
    invalid_arg "Compact_json.from_substring";
  let buffer = Bytes.create len in
  String.blit s off buffer 0 len;
  let lexer = lexer_for buffer in
  (* A valid prefix is insufficient. Use the ordinary reader for trailing
     input and replay failures from the start for exact diagnostics.
     The compact reader has its own stack frames. Unwind them before
     trying the ordinary reader once, with its own nesting capacity. *)
  let state = Yojson.init_lexer () in
  match
    let json = Reader.value { text = s; off; limit = off + len; state; lexer } in
    if lexer.lex_curr_pos < len then Yojson.Safe.read_space state lexer;
    json
  with
  | json when lexer.lex_curr_pos = len -> json
  | exception Stack_overflow ->
    Yojson.Safe.from_string
      (if off = 0 && len = String.length s then s else String.sub s off len)
  | _ | exception (Reader.Replay | Yojson.End_of_input | Yojson.Json_error _ | Failure _) ->
    (* A diagnostic may quote an earlier, already unescaped string. *)
    String.blit s off buffer 0 len;
    replay buffer
;;

let from_string s = from_substring s ~off:0 ~len:(String.length s)
;;
