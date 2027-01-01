(* Shared byte-wise search using [String.index_from_opt] (libc [memchr]) to
   jump straight to candidate start bytes before checking the remaining
   bytes of [needle].  Caller must ensure [pos >= 0], [needle_len > 0], and
   [pos <= hay_len - needle_len]. *)
let find_substring_from haystack hay_len needle needle_len pos =
  let first = String.unsafe_get needle 0 in
  let last = hay_len - needle_len in
  let rec match_tail i j =
    if j = needle_len then true
    else if Char.equal (String.unsafe_get haystack (i + j))
              (String.unsafe_get needle j)
    then match_tail i (j + 1)
    else false
  in
  let rec loop i =
    if i > last then None
    else
      match String.index_from_opt haystack i first with
      | None -> None
      | Some hit ->
          if hit > last then None
          else if needle_len = 1 || match_tail hit 1 then Some hit
          else loop (hit + 1)
  in
  loop pos

(* Byte-wise substring containment.

   Empty-needle short-circuits to [true] (matching [Re.str ""] / [Re.execp]
   semantics that callers relied on). *)
let contains_substring haystack needle =
  let hay_len = String.length haystack in
  let needle_len = String.length needle in
  if needle_len = 0 then true
  else if needle_len > hay_len then false
  else Option.is_some (find_substring_from haystack hay_len needle needle_len 0)

(* Byte-wise substring search: returns the index of the first match at or
   after [pos] (default 0), or [None] if absent. Empty needle returns
   [Some pos], matching [Re.exec_opt (Re.str "" |> Re.compile)] semantics. *)
let find_substring ?(pos = 0) haystack needle =
  if pos < 0 then invalid_arg "String_util.find_substring: negative position";
  let hay_len = String.length haystack in
  let needle_len = String.length needle in
  if needle_len = 0 then Some pos
  else if pos > hay_len - needle_len then None
  else find_substring_from haystack hay_len needle needle_len pos

(* Byte-wise substring search from the end: returns the index of the last
   match, or [None] if absent. Empty needle returns [Some (String.length
   haystack)], the last index an empty match can start at. *)
let rfind_substring haystack needle =
  let hay_len = String.length haystack in
  let needle_len = String.length needle in
  if needle_len = 0 then Some hay_len
  else if needle_len > hay_len then None
  else
    let first = String.unsafe_get needle 0 in
    let rec match_tail i j =
      if j = needle_len then true
      else if Char.equal (String.unsafe_get haystack (i + j))
                (String.unsafe_get needle j)
      then match_tail i (j + 1)
      else false
    in
    let rec loop i =
      if i < 0 then None
      else
        match String.rindex_from_opt haystack i first with
        | None -> None
        | Some hit ->
            if needle_len = 1 || match_tail hit 1 then Some hit
            else loop (hit - 1)
    in
    loop (hay_len - needle_len)

(* The caller has established that the whole needle fits at [i]. *)
let rec matches_at_ci haystack needle i j =
  if j = String.length needle then true
  else
    let h = Char.lowercase_ascii (String.unsafe_get haystack (i + j)) in
    let n = Char.lowercase_ascii (String.unsafe_get needle j) in
    h = n && matches_at_ci haystack needle i (j + 1)

let contains_substring_ci haystack needle =
  let hay_len = String.length haystack in
  let needle_len = String.length needle in
  if needle_len = 0 then false
  else if needle_len > hay_len then false
  else
    let last = hay_len - needle_len in
    let rec loop i =
      if i > last then false
      else if matches_at_ci haystack needle i 0 then true
      else loop (i + 1)
    in
    loop 0

(* Labeled-arg wrapper.  Keeper/runtime modules use [~needle] to
   avoid positional-argument mistakes at call sites with multiple
   string parameters. *)
let string_contains_substring ~(needle : string) (haystack : string) : bool =
  contains_substring haystack needle

(* ASCII case-insensitive prefix check.  No allocation; lowercases
   byte by byte during compare. *)
let starts_with_ci ~prefix s =
  let plen = String.length prefix in
  let slen = String.length s in
  if plen > slen then false
  else
    let rec match_at i =
      if i = plen then true
      else
        let p = Char.lowercase_ascii (String.unsafe_get prefix i) in
        let c = Char.lowercase_ascii (String.unsafe_get s i) in
        if p <> c then false else match_at (i + 1)
    in
    match_at 0

(* Whitespace tokenization for free-text queries.  ASCII whitespace
   only; multibyte text passes through opaquely so UTF-8 tokens stay
   intact. *)
let is_ascii_space = function
  | ' ' | '\t' | '\n' | '\r' -> true
  | _ -> false

let query_tokens query =
  let len = String.length query in
  let rec skip_spaces i =
    if i < len && is_ascii_space (String.unsafe_get query i)
    then skip_spaces (i + 1)
    else i
  in
  let rec scan_token i =
    if i < len && not (is_ascii_space (String.unsafe_get query i))
    then scan_token (i + 1)
    else i
  in
  let rec loop i acc =
    let start = skip_spaces i in
    if start >= len then List.rev acc
    else
      let stop = scan_token start in
      let token = String.sub query start (stop - start) in
      loop stop (token :: acc)
  in
  loop 0 []

let is_ascii_word = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' -> true
  | _ -> false

let query_token_is_whole_word token =
  String.length token > 0 && String.length token < 3 && String.for_all is_ascii_word token

(* Trigram search cannot rank shorter terms. Short ASCII names use ASCII
   word boundaries: RC excludes source/SRC, while RC가 retains Korean suffixes.
   Longer and UTF-8 terms keep substring matching. Phrase endpoints obey the
   same rule so "RC policy" does not match "SRC policy".

   Whether a match of [term] needs a boundary before it and after it, and [None]
   for a term without a token, which matches nothing. *)
let query_term_boundaries term =
  match query_tokens term with
  | [] -> None
  | tokens ->
    Some
      ( query_token_is_whole_word (List.hd tokens)
      , query_token_is_whole_word (List.hd (List.rev tokens)) )

let boundaries_at haystack ~at ~after ~left ~right =
  (not left || at = 0 || not (is_ascii_word haystack.[at - 1]))
  && (not right || after = String.length haystack || not (is_ascii_word haystack.[after]))

(* Only ASCII letters have case variants under the search contract.
   Prepare the search once. A case-invariant term can use the byte search
   on the original text. Other terms fold just the bytes being compared. *)
let query_term_from term (left, right) =
  let width = String.length term in
  let literal = String.for_all (fun c -> Char.lowercase_ascii c = Char.uppercase_ascii c) term in
  let rec folded text last pos =
    if pos > last then None
    else if matches_at_ci text term pos 0 then Some pos
    else folded text last (pos + 1)
  in
  let rec find haystack pos =
    let next =
      if literal then find_substring ~pos haystack term
      else folded haystack (String.length haystack - width) pos
    in
    match next with
    | None -> None
    | Some at when boundaries_at haystack ~at ~after:(at + width) ~left ~right -> next
    | Some at -> find haystack (at + 1)
  in
  find

let find_query_term_ci haystack term =
  match query_term_boundaries term with
  | None -> None
  | Some bounds -> query_term_from term bounds haystack 0

module Memory_term = struct
  let ends token =
    let length = String.length token in
    length > 0 && is_ascii_word token.[0], length > 0 && is_ascii_word token.[length - 1]

  let needs_boundaries token =
    let left, right = ends token in
    left || right

  let aligned_at text ~token ~at =
    let left, right = ends token in
    boundaries_at text ~at ~after:(at + String.length token) ~left ~right

  let bounds term =
    if String.for_all is_ascii_space term then None else Some (ends term)

  let frequency_ci ~term =
    match bounds term with
    | None -> Fun.const 0
    | Some edges ->
      let find = query_term_from term edges in
      let rec count text hits pos =
        match find text pos with
        | None -> hits
        | Some at -> count text (hits + 1) (at + 1)
      in
      fun text -> count text 0 0

  let iter_words emit text =
    let length = String.length text in
    let rec walk start at =
      if at < length && is_ascii_word text.[at] then walk start (at + 1)
      else (
        if start < at then emit (String.lowercase_ascii (String.sub text start (at - start)));
        if at < length then walk (at + 1) (at + 1))
    in
    walk 0 0

  let contains_ci text term =
    match bounds term with
    | None -> false
    | Some (false, false) -> contains_substring_ci text term
    | Some edges -> Option.is_some (query_term_from term edges text 0)

  type occurrences = Absent | Interior_only | Aligned_only | Both

  let observe_ci ~term =
    let find = query_term_from term (false, false) in
    let rec check seen text pos =
      if seen = Both then Both
      else match find text pos with
      | None -> seen
      | Some at ->
        let next = match seen, aligned_at text ~token:term ~at with
          | (Absent | Aligned_only), true -> Aligned_only
          | (Absent | Interior_only), false -> Interior_only
          | Interior_only, true | Aligned_only, false | Both, _ -> Both
        in
        check next text (at + 1)
    in
    if String.length term = 0 then fun seen _ -> seen
    else fun seen text -> check seen text 0
end

let contains_query_term_ci haystack term =
  match query_term_boundaries term with
  | None -> false
  | Some (false, false) -> contains_substring_ci haystack term
  | Some bounds -> Option.is_some (query_term_from term bounds haystack 0)

let contains_all_query_terms_ci haystack query =
  match query_tokens query with
  | [] -> false
  | tokens -> List.for_all (contains_query_term_ci haystack) tokens

(* Token-AND containment: every whitespace-separated token of [query]
   must appear in [haystack] as a case-insensitive substring, in any
   order with arbitrary gaps ("갑오징어 ... 소주" matches the query
   "소주 갑오징어").  Agglutinative suffixes are covered by substring
   matching ("소주를" contains "소주").  A query with no tokens yields
   [false], matching [contains_substring_ci]'s empty-needle behavior. *)
let contains_all_tokens_ci haystack query =
  match query_tokens query with
  | [] -> false
  | tokens -> List.for_all (contains_substring_ci haystack) tokens

(* ASCII case-insensitive equality.  No allocation; equivalent to
   [String.lowercase_ascii a = String.lowercase_ascii b] but
   short-circuits on length and on first mismatching byte. *)
let equals_ci a b =
  let la = String.length a in
  if la <> String.length b then false
  else
    let rec match_at i =
      if i = la then true
      else
        let ca = Char.lowercase_ascii (String.unsafe_get a i) in
        let cb = Char.lowercase_ascii (String.unsafe_get b i) in
        if ca <> cb then false else match_at (i + 1)
    in
    match_at 0

(* Byte-wise non-overlapping replace: scans [haystack] for [needle] and
   substitutes [by] for each occurrence. Empty needle is a no-op (would
   loop forever otherwise). Skips ahead by [needle_len] after a match,
   matching [Re.replace_string] semantics for non-overlapping replacement. *)
let replace_substring ~needle ~by haystack =
  let hay_len = String.length haystack in
  let needle_len = String.length needle in
  if needle_len = 0 || needle_len > hay_len then haystack
  else
    match find_substring_from haystack hay_len needle needle_len 0 with
    | None -> haystack
    | Some first_hit ->
        let buf = Buffer.create hay_len in
        let rec loop start hit =
          if hit > start then
            Buffer.add_substring buf haystack start (hit - start);
          Buffer.add_string buf by;
          let next = hit + needle_len in
          if next > hay_len - needle_len then begin
            if next < hay_len then
              Buffer.add_substring buf haystack next (hay_len - next)
          end else
            match find_substring_from haystack hay_len needle needle_len next with
            | None ->
                if next < hay_len then
                  Buffer.add_substring buf haystack next (hay_len - next)
            | Some next_hit -> loop next next_hit
        in
        loop 0 first_hit;
        Buffer.contents buf

type truncation =
  | Untouched of string
  | Truncated of { prefix : string; suffix : string; dropped_bytes : int }

let utf8_char_boundary s idx =
  let cut = Utf8_boundary.at_or_before s idx in
  (* A stray continuation following ASCII has no lead byte. Preserve
     the complete ASCII character immediately before it. *)
  if cut < idx && cut < String.length s && Char.code s.[cut] < 0x80
  then cut + 1
  else cut

let utf8_safe ~max_bytes ~suffix s =
  let len = String.length s in
  if len <= max_bytes then Untouched s
  else
    let suffix_len = String.length suffix in
    let budget = max 0 (max_bytes - suffix_len) in
    let cut = utf8_char_boundary s budget in
    let prefix = String.sub s 0 cut in
    Truncated { prefix; suffix; dropped_bytes = len - cut }

let to_string = function
  | Untouched s -> s
  | Truncated { prefix; suffix; _ } -> prefix ^ suffix

let was_truncated = function
  | Untouched _ -> false
  | Truncated _ -> true

let is_valid_utf8 s =
  let len = String.length s in
  let rec loop i =
    if i >= len then true
    else
      let dec = String.get_utf_8_uchar s i in
      let dlen = Uchar.utf_decode_length dec in
      if dlen > 0 && Uchar.utf_decode_is_valid dec then loop (i + dlen) else false
  in
  loop 0

(* Characters, not bytes: callers bound what a reader sees — a schema
   maxLength, a statement-length cut — and a byte count would reject a
   Korean string well under the declared bound. [utf_decode_length] is at
   least 1 even for an invalid byte, so the walk always advances and a
   stray byte counts as one character. *)
let utf8_length s =
  let len = String.length s in
  let rec loop index count =
    if index >= len
    then count
    else
      let decoded = String.get_utf_8_uchar s index in
      loop (index + Uchar.utf_decode_length decoded) (count + 1)
  in
  loop 0 0

(* The walk of [utf8_length], so the two agree on a stray byte. A character
   takes at least one byte, so text of no more bytes than [chars] ends first. *)
let utf8_offset ?(from = 0) s ~chars =
  let len = String.length s in
  let rec loop index left =
    if left <= 0 || index >= len
    then index
    else
      let decoded = String.get_utf_8_uchar s index in
      loop (index + Uchar.utf_decode_length decoded) (left - 1)
  in
  if len - from <= chars then len else loop from chars

let utf8_char_prefix ~max_chars s = String.sub s 0 (utf8_offset s ~chars:max_chars)

let utf8_truncate ~max_chars ~suffix s =
  let len = String.length s in
  if utf8_offset s ~chars:max_chars = len then Untouched s
  else
    let cut = utf8_offset s ~chars:(max_chars - utf8_length suffix) in
    Truncated { prefix = String.sub s 0 cut; suffix; dropped_bytes = len - cut }

let utf8_prefix ~max_bytes s =
  if max_bytes <= 0 then ""
  else
    let len = String.length s in
    if len <= max_bytes then s
    else String.sub s 0 (utf8_char_boundary s max_bytes)

(* Walk forward from the byte cut past continuation bytes (0b10xxxxxx). The
   walk also runs when [s] already fits: a ring-buffer tail can begin inside a
   character that the ring overwrote. Valid UTF-8 never starts with a
   continuation byte, so such input comes back unchanged. *)
let utf8_suffix ~max_bytes s =
  if max_bytes <= 0 then ""
  else
    let len = String.length s in
    let start = Utf8_boundary.at_or_after s (len - max_bytes) in
    if start = 0 then s else String.sub s start (len - start)

(* The length of the sequence a lead byte opens; [None] for a byte that opens
   none (a continuation byte, or 0xF8..0xFF). *)
let utf8_sequence_length c =
  let b = Char.code c in
  if b land 0x80 = 0 then Some 1
  else if b land 0xE0 = 0xC0 then Some 2
  else if b land 0xF0 = 0xE0 then Some 3
  else if b land 0xF8 = 0xF0 then Some 4
  else None

(* Walk back over the last bytes to the lead byte of the last character. Only
   a lead byte that opens more bytes than remain marks a cut; a run of
   continuation bytes with no lead in reach is not one, so it is kept. *)
let utf8_complete_prefix s =
  let len = String.length s in
  let lowest_lead = max 0 (len - (Uchar.max_utf_8_decode_length - 1)) in
  let rec scan i =
    if i < lowest_lead then len
    else if Utf8_boundary.is_continuation s.[i] then scan (i - 1)
    else
      match utf8_sequence_length s.[i] with
      | Some n when i + n > len -> i
      | Some _ | None -> len
  in
  let cut = scan (len - 1) in
  if cut = len then s else String.sub s 0 cut

(* U+FFFD REPLACEMENT CHARACTER: what Unicode designates for a malformed
   sequence a decoder had to give up on. *)
let utf8_replacement_char = "\xEF\xBF\xBD"

let sanitize_utf8 s =
  if is_valid_utf8 s then s
  else begin
    let len = String.length s in
    let buf = Buffer.create (len + 8) in
    let rec loop i =
      if i < len then begin
        let dec = String.get_utf_8_uchar s i in
        (* [utf_decode_length] is strictly positive for a malformed decode
           too: the bytes the decoder consumed before it gave up. *)
        let dlen = max 1 (Uchar.utf_decode_length dec) in
        if Uchar.utf_decode_is_valid dec then Buffer.add_substring buf s i dlen
        else Buffer.add_string buf utf8_replacement_char;
        loop (i + dlen)
      end
    in
    loop 0;
    Buffer.contents buf
  end

(* A top-level loop: String.for_all builds a closure on every call, and a
   streaming reply asks this of each of its 60k lines on every frame. *)
let rec blank_from value index =
  index >= String.length value
  || (match value.[index] with
      | ' ' | '\012' | '\n' | '\r' | '\t' -> blank_from value (index + 1)
      | _ -> false)

let is_blank value = blank_from value 0

let require_non_blank ~field value =
  if is_blank value
  then Error (Printf.sprintf "%s must not be empty or whitespace-only" field)
  else Ok ()

let length_prefixed parts =
  String.concat ""
    (List.map
       (fun part -> string_of_int (String.length part) ^ ":" ^ part)
       parts)

let collapse_whitespace value =
  let words = Buffer.create (String.length value) in
  let between_words = ref false in
  String.iter
    (function
      | ' ' | '\012' | '\n' | '\r' | '\t' -> between_words := Buffer.length words > 0
      | byte ->
        if !between_words then Buffer.add_char words ' ';
        between_words := false;
        Buffer.add_char words byte)
    value;
  Buffer.contents words

let trim_nonempty value =
  let v = String.trim value in
  if v = "" then None else Some v

(* The .mli says this maps trim_nonempty over an option, and it now does.
   Written out a second time, the two could drift apart under a one-sided
   edit -- which is the shape #26618 was filed about. *)
let option_trim opt = Option.bind opt trim_nonempty

let strip_trailing_cr s =
  let len = String.length s in
  if len > 0 && s.[len - 1] = '\r' then String.sub s 0 (len - 1) else s

let first_line text =
  match String.index_opt text '\n' with
  | Some i -> String.sub text 0 i
  | None -> text

let first_nonblank_line text =
  let len = String.length text in
  let rec scan start =
    if start >= len then None
    else
      let next_nl = match String.index_from_opt text start '\n' with
        | Some i -> i
        | None -> len
      in
      let line = String.sub text start (next_nl - start) in
      match trim_nonempty line with
      | Some _ as found -> found
      | None -> scan (next_nl + 1)
  in
  scan 0

(* XML 1.0 entity escape.  Order matters: [&] first so that the
   ampersands introduced by the other replacements are not
   double-escaped. *)
let escape_xml s =
  let len = String.length s in
  let rec needs_escape i =
    if i >= len then false
    else match String.unsafe_get s i with
      | '&' | '<' | '>' | '"' | '\'' -> true
      | _ -> needs_escape (i + 1)
  in
  if not (needs_escape 0) then s
  else
    let buf = Buffer.create (len + 16) in
    for i = 0 to len - 1 do
      match String.unsafe_get s i with
      | '&' -> Buffer.add_string buf "&amp;"
      | '<' -> Buffer.add_string buf "&lt;"
      | '>' -> Buffer.add_string buf "&gt;"
      | '"' -> Buffer.add_string buf "&quot;"
      | '\'' -> Buffer.add_string buf "&apos;"
      | c -> Buffer.add_char buf c
    done;
    Buffer.contents buf

let escape_xml_text s =
  let buf = Buffer.create (String.length s + 16) in
  String.iter
    (function
      | '&' -> Buffer.add_string buf "&amp;"
      | '<' -> Buffer.add_string buf "&lt;"
      | '>' -> Buffer.add_string buf "&gt;"
      | c -> Buffer.add_char buf c)
    s;
  Buffer.contents buf

let compact_text ?(max_len = 160) raw =
  let normalized =
    if not (String.contains raw '\n') then String.trim raw
    else
      let len = String.length raw in
      let buf = Buffer.create (min len max_len) in
      let rec scan_line start =
        if start >= len then ()
        else
          let stop = match String.index_from_opt raw start '\n' with
            | Some i -> i
            | None -> len
          in
          let line = String.trim (String.sub raw start (stop - start)) in
          if line <> "" then begin
            if Buffer.length buf > 0 then Buffer.add_char buf ' ';
            Buffer.add_string buf line
          end;
          if stop < len then scan_line (stop + 1)
      in
      scan_line 0;
      Buffer.contents buf
  in
  if normalized = "" then ""
  else utf8_truncate ~max_chars:max_len ~suffix:"…" normalized |> to_string

(* One spelling test for the canonical stored form of a SHA-256: 64 lowercase
   hex characters. Before this lived here, three surfaces wrote the same
   triple guard (length, lowercase, hex alphabet) by hand — two of them
   through Digestif.of_hex_opt behind length+lowercase guards, which this
   predicate decides identically without the dependency. *)
let is_lowercase_sha256_hex value =
  String.length value = 64
  && String.for_all
       (function
         | '0' .. '9' | 'a' .. 'f' -> true
         | _ -> false)
       value

(* The boolean words an operator writes in an environment variable, a header
   or a config value. *)
let bool_of_word raw =
  match String.lowercase_ascii (String.trim raw) with
  | "1" | "true" | "yes" | "y" | "on" -> Some true
  | "0" | "false" | "no" | "n" | "off" -> Some false
  | _ -> None
