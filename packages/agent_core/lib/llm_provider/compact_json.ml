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

(* Invert two-byte JSON escapes on the fast path, including [\/]. Non-surrogate
   [\uXXXX] escapes are decoded directly; surrogate pairs and malformed escapes
   fall back to Yojson's lexer for exact diagnostics. *)
let short_escapes =
  let table = Array.make 256 None in
  Array.iteri
    (fun code escaped ->
      if String.length escaped = 2 && escaped.[0] = '\\' then
        table.(Char.code escaped.[1]) <- Some (Char.chr code))
    escapes;
  table.(Char.code '/') <- Some '/';
  table
;;

let hex_digit = function
  | '0' .. '9' as c -> Char.code c - Char.code '0'
  | 'a' .. 'f' as c -> Char.code c - Char.code 'a' + 10
  | 'A' .. 'F' as c -> Char.code c - Char.code 'A' + 10
  | _ -> -1
;;

let decode_hex4 s i =
  let a = hex_digit (String.unsafe_get s i) in
  let b = hex_digit (String.unsafe_get s (i + 1)) in
  let c = hex_digit (String.unsafe_get s (i + 2)) in
  let d = hex_digit (String.unsafe_get s (i + 3)) in
  if a < 0 || b < 0 || c < 0 || d < 0 then -1
  else (a lsl 12) lor (b lsl 8) lor (c lsl 4) lor d
;;

let utf8_length_bmp cp =
  if cp < 0x80 then 1
  else if cp < 0x800 then 2
  else 3
;;

let write_utf8_bmp buf pos cp =
  if cp < 0x80 then (
    Bytes.unsafe_set buf pos (Char.chr cp);
    pos + 1)
  else if cp < 0x800 then (
    Bytes.unsafe_set buf pos (Char.chr (0xC0 lor (cp lsr 6)));
    Bytes.unsafe_set buf (pos + 1) (Char.chr (0x80 lor (cp land 0x3F)));
    pos + 2)
  else (
    Bytes.unsafe_set buf pos (Char.chr (0xE0 lor (cp lsr 12)));
    Bytes.unsafe_set buf (pos + 1) (Char.chr (0x80 lor ((cp lsr 6) land 0x3F)));
    Bytes.unsafe_set buf (pos + 2) (Char.chr (0x80 lor (cp land 0x3F)));
    pos + 3)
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

let is_value_delimiter = function
  | ' ' | '\t' | '\r' | '\n' | ',' | ']' | '}' -> true
  | _ -> false
;;

let max_safe_int_digits = if Sys.word_size = 64 then 18 else 9

(* Zero-copy reader directly over the source slice [off .. off + len).
   Allocates only the final decoded OCaml values: no full-slice scratch copy
   unless an unusual construct (comments, unquoted keys, surrogate escapes,
   NaN/Infinity, or a syntax error) asks the ordinary Yojson lexer to decide. *)
module Reader = struct
  type t =
    { text : string
    ; limit : int
    ; mutable pos : int
    ; mutable state : Yojson.lexer_state option
    }

  exception Replay

  let get_state t =
    match t.state with
    | Some state -> state
    | None ->
      let state = Yojson.init_lexer () in
      t.state <- Some state;
      state
  ;;

  let peek t =
    if t.pos >= t.limit then raise_notrace Replay;
    String.unsafe_get t.text t.pos
  ;;

  let rec skip_space t =
    if t.pos < t.limit then
      match String.unsafe_get t.text t.pos with
      | ' ' | '\t' | '\r' | '\n' ->
        t.pos <- t.pos + 1;
        skip_space t
      | '/' -> raise_notrace Replay
      | _ -> ()
  ;;

  let token t =
    skip_space t;
    peek t
  ;;

  let advance t = t.pos <- t.pos + 1

  let quoted t =
    let s = t.text in
    let limit = t.limit in
    let start = t.pos + 1 in
    let stop = next_escape_before s limit start in
    if stop < limit && Char.equal (String.unsafe_get s stop) '"' then (
      t.pos <- stop + 1;
      String.sub s start (stop - start))
    else (
      let rec measure acc last =
        if last >= limit then raise_notrace Replay
        else
          match String.unsafe_get s last with
          | '"' -> acc, last
          | '\\' when last + 1 < limit ->
            let esc = String.unsafe_get s (last + 1) in
            (match short_escapes.(Char.code esc) with
             | Some _ ->
               let first = last + 2 in
               let next = next_escape_before s limit first in
               measure (acc + 1 + (next - first)) next
             | None ->
               if Char.equal esc 'u' && last + 6 <= limit then (
                 let cp = decode_hex4 s (last + 2) in
                 if cp >= 0 && (cp < 0xD800 || cp > 0xDFFF) then (
                   let first = last + 6 in
                   let next = next_escape_before s limit first in
                   measure (acc + utf8_length_bmp cp + (next - first)) next)
                 else raise_notrace Replay)
               else raise_notrace Replay)
          | _ -> raise_notrace Replay
      in
      let exact_len, close_quote = measure (stop - start) stop in
      let dst = Bytes.create exact_len in
      let prefix_len = stop - start in
      if prefix_len > 0 then String.blit s start dst 0 prefix_len;
      let rec fill dst_pos last =
        if last = close_quote then (
          t.pos <- close_quote + 1;
          Bytes.unsafe_to_string dst)
        else (
          let esc = String.unsafe_get s (last + 1) in
          match short_escapes.(Char.code esc) with
          | Some c ->
            Bytes.unsafe_set dst dst_pos c;
            let first = last + 2 in
            let next = next_escape_before s limit first in
            let run = next - first in
            if run > 0 then String.blit s first dst (dst_pos + 1) run;
            fill (dst_pos + 1 + run) next
          | None ->
            let cp = decode_hex4 s (last + 2) in
            let dst_pos = write_utf8_bmp dst dst_pos cp in
            let first = last + 6 in
            let next = next_escape_before s limit first in
            let run = next - first in
            if run > 0 then String.blit s first dst dst_pos run;
            fill (dst_pos + run) next)
      in
      fill prefix_len stop)
  ;;

  let match_keyword t kw result =
    let klen = String.length kw in
    let start = t.pos in
    let stop = start + klen in
    if stop > t.limit then raise_notrace Replay;
    let rec eq i =
      i = klen
      || (Char.equal (String.unsafe_get t.text (start + i)) (String.unsafe_get kw i)
          && eq (i + 1))
    in
    if not (eq 0) then raise_notrace Replay;
    if stop < t.limit && not (is_value_delimiter (String.unsafe_get t.text stop)) then
      raise_notrace Replay;
    t.pos <- stop;
    result
  ;;

  let read_number t =
    let s = t.text in
    let limit = t.limit in
    let start = t.pos in
    let rec find_end i =
      if i >= limit then i
      else
        let c = String.unsafe_get s i in
        if is_value_delimiter c then i
        else if Char.equal c '/' then raise_notrace Replay
        else find_end (i + 1)
    in
    let stop = find_end start in
    let tok_len = stop - start in
    if tok_len <= 0 then raise_notrace Replay;
    let first = String.unsafe_get s start in
    let rec parse_nonneg_int i acc =
      if i = stop then (
        t.pos <- stop;
        `Int acc)
      else
        let c = String.unsafe_get s i in
        if c >= '0' && c <= '9' then
          parse_nonneg_int (i + 1) ((acc * 10) + (Char.code c - Char.code '0'))
        else raise_notrace Replay
    in
    if tok_len = 1 && first >= '0' && first <= '9' then (
      t.pos <- stop;
      `Int (Char.code first - Char.code '0'))
    else if tok_len <= max_safe_int_digits && first >= '1' && first <= '9' then
      match parse_nonneg_int (start + 1) (Char.code first - Char.code '0') with
      | v -> v
      | exception Replay ->
        let lexbuf = Lexing.from_string (String.sub s start tok_len) in
        let v = Yojson.Safe.read_t (get_state t) lexbuf in
        if lexbuf.lex_curr_pos = tok_len then (t.pos <- stop; v)
        else raise_notrace Replay
    else if tok_len <= 128 then (
      let lexbuf = Lexing.from_string (String.sub s start tok_len) in
      let v = Yojson.Safe.read_t (get_state t) lexbuf in
      if lexbuf.lex_curr_pos = tok_len then (t.pos <- stop; v)
      else raise_notrace Replay)
    else raise_notrace Replay
  ;;

  let rec value t : Yojson.Safe.t =
    match token t with
    | '"' -> `String (quoted t)
    | '{' ->
      advance t;
      if token t = '}' then (advance t; `Assoc []) else fields t []
    | '[' ->
      advance t;
      if token t = ']' then (advance t; `List []) else items t []
    | 't' -> match_keyword t "true" (`Bool true)
    | 'f' -> match_keyword t "false" (`Bool false)
    | 'n' -> match_keyword t "null" `Null
    | '-' | '0' .. '9' -> read_number t
    | _ -> raise_notrace Replay

  and items t rev =
    let rev = value t :: rev in
    match token t with
    | ']' -> advance t; `List (List.rev rev)
    | ',' -> advance t; items t rev
    | _ -> raise_notrace Replay

  and fields t rev =
    if token t <> '"' then raise_notrace Replay;
    let name = quoted t in
    if token t <> ':' then raise_notrace Replay;
    advance t;
    let rev = (name, value t) :: rev in
    match token t with
    | '}' -> advance t; `Assoc (List.rev rev)
    | ',' -> advance t; fields t rev
    | _ -> raise_notrace Replay
  ;;
end

let from_substring s ~off ~len =
  if off < 0 || len < 0 || off > String.length s - len then
    invalid_arg "Compact_json.from_substring";
  let limit = off + len in
  let reader = { Reader.text = s; limit; pos = off; state = None } in
  match
    let json = Reader.value reader in
    Reader.skip_space reader;
    json
  with
  | json when reader.pos = limit -> json
  | exception Stack_overflow ->
    Yojson.Safe.from_string
      (if off = 0 && len = String.length s then s else String.sub s off len)
  | _ | exception (Reader.Replay | Yojson.End_of_input | Yojson.Json_error _ | Failure _) ->
    let buffer = Bytes.create len in
    String.blit s off buffer 0 len;
    replay buffer
;;

let from_string s = from_substring s ~off:0 ~len:(String.length s)
;;
