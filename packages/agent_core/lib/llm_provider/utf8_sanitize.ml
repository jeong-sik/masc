(** Replace invalid UTF-8 sequences with the U+FFFD replacement character and
    disallowed control characters with spaces. Valid UTF-8 with no control
    chars is passed through unchanged. O(n).

    Validity is decided by the OCaml Stdlib UTF-8 decoder
    ([String.is_valid_utf_8] / [String.get_utf_8_uchar]), so overlong
    encodings, UTF-16 surrogates (U+D800..U+DFFF), and code points above
    U+10FFFF are rejected per the Unicode standard. A hand-rolled byte-length
    check cannot reject those classes (e.g. the overlong [0xC0 0x80] has a
    structurally well-formed lead byte and continuation), which is why this
    delegates to the Stdlib decoder.

    Control characters (0x00-0x1F except LF/CR/TAB, plus DEL 0x7F) break LLM
    prompt formatting. Replacing them at agent core level prevents consumers from
    needing their own sanitize pass.

    @since 0.138.0 — control character sanitization added
    @since 0.139.0 — UTF-8 validation delegated to the Stdlib decoder *)

(** True for ASCII control characters that break prompt formatting.
    LF (0x0A), CR (0x0D), TAB (0x09) are kept — prompts rely on them.
    All disallowed control characters are single-byte ASCII (< 0x80). *)
let[@inline always] is_disallowed_control byte =
  (byte < 0x20 && byte <> 0x0A && byte <> 0x0D && byte <> 0x09) || byte = 0x7F
;;

(* Find the next byte that changes. ASCII needs no UTF-8 decoding and a
   valid multibyte scalar cannot contain an ASCII control. *)
let rec next_replacement ~replace_controls s i =
  if i = String.length s then i
  else
    let byte = Char.code s.[i] in
    if byte < 0x80 then
      if replace_controls && is_disallowed_control byte then i
      else next_replacement ~replace_controls s (i + 1)
    else
      let dec = String.get_utf_8_uchar s i in
      if Uchar.utf_decode_is_valid dec then
        next_replacement ~replace_controls s (i + Uchar.utf_decode_length dec)
      else i
;;

(* Consume adjacent replacements directly. A clean scalar starts the next
   contiguous byte span to copy. *)
let rewrite_from ~replace_controls s first =
  let len = String.length s in
  let buf = Buffer.create len in
  if first > 0 then Buffer.add_substring buf s 0 first;
  let rec copy i =
    if i < len then (
      let dec = String.get_utf_8_uchar s i in
      let next = i + Uchar.utf_decode_length dec in
      if not (Uchar.utf_decode_is_valid dec) then (
        Buffer.add_utf_8_uchar buf Uchar.rep;
        copy next)
      else if replace_controls && is_disallowed_control (Uchar.to_int (Uchar.utf_decode_uchar dec))
      then (
        Buffer.add_char buf ' ';
        copy next)
      else (
        let stop = next_replacement ~replace_controls s next in
        if stop = i + 1 then Buffer.add_char buf s.[i]
        else Buffer.add_substring buf s i (stop - i);
        copy stop))
  in
  copy first;
  Buffer.contents buf
;;

(* For each ASCII byte, subtracting 0x20 sets the high bit below space.
   Adding one sets it at DEL. Carries or borrows between adjacent bytes can
   flag extra candidates, so the scalar check decides every replacement. *)
let[@inline always] control_candidate bytes =
  let open Int64 in
  let below_space = sub bytes 0x2020202020202020L in
  let above_tilde = add bytes 0x0101010101010101L in
  logand (logand (logor below_space above_tilde) (lognot bytes)) 0x8080808080808080L <> 0L
;;

(* [non_ascii] is the start of the first group containing a high byte,
   or the input length while everything seen is ASCII. Only a known ASCII
   prefix may be skipped when returning to the decoder. For clean non-ASCII
   text the Stdlib can validate the whole string without decoding each
   code point separately in OCaml. *)
let rec scan s i non_ascii =
  let len = String.length s in
  if i <= len - 8 then (
    let bytes = String.get_int64_ne s i in
    let non_ascii =
      if non_ascii = len && Int64.logand bytes 0x8080808080808080L <> 0L
      then i else non_ascii
    in
    if control_candidate bytes then check_bytes s i non_ascii (i + 8)
    else scan s (i + 8) non_ascii)
  else if i < len then check_bytes s i non_ascii len
  else if non_ascii = len || String.is_valid_utf_8 s then len
  else next_replacement ~replace_controls:true s non_ascii

and check_bytes s i non_ascii stop =
  if i = stop then scan s i non_ascii
  else (
    let byte = Char.code s.[i] in
    if byte >= 0x80 then check_bytes s (i + 1) (min non_ascii i) stop
    else if not (is_disallowed_control byte) then check_bytes s (i + 1) non_ascii stop
    else if non_ascii >= i then i else next_replacement ~replace_controls:true s non_ascii)
;;

(* A truncated stream may end inside a code point. Test a suffix with
   the same decoder first, before attempting bulk validation. At least one
   of four consecutive byte positions in valid UTF-8 starts a scalar, even
   when the suffix begins mid-character. Success here is only a hint. *)
let rec clean_suffix s i =
  let len = String.length s in
  i < len - 4
  && (next_replacement ~replace_controls:true s i = len || clean_suffix s (i + 1))
;;

(* On short non-ASCII strings the scalar decoder costs less than checking
   a suffix and running two scans. 64 is a local crossover from a byte-length
   sweep, with no effect on which bytes are admitted or replaced. *)
let first_replacement s =
  let len = String.length s in
  if len < 8
     || (Int64.logand (String.get_int64_ne s (len - 8)) 0x8080808080808080L <> 0L
         && (len < 64 || not (clean_suffix s (len - 8))))
  then next_replacement ~replace_controls:true s 0
  else scan s 0 len
;;

let sanitize s =
  let first = first_replacement s in
  if first = String.length s then s else rewrite_from ~replace_controls:true s first
;;

let repair_invalid_utf8 s =
  if String.is_valid_utf_8 s then s else rewrite_from ~replace_controls:false s 0
;;

(* === Inline tests === *)

let[@warning "-32"] replacement = "\xEF\xBF\xBD" (* UTF-8 for U+FFFD *)

(** Every sanitized output is, by construction, valid UTF-8. *)
let[@warning "-32"] is_valid out = String.is_valid_utf_8 out

let%test "ascii only unchanged" =
  let s = "Hello, world 123" in
  sanitize s == s (* physical equality: no allocation *)
;;

let%test "valid utf8 korean unchanged" =
  let s = "\xED\x95\x9C\xEA\xB5\xAD\xEC\x96\xB4" in
  (* "한국어" *)
  sanitize s == s
;;

let%test "valid utf8 emoji unchanged" =
  let s = "\xF0\x9F\x98\x80" in
  (* U+1F600 grinning face *)
  sanitize s == s
;;

let%test "empty string" =
  let s = "" in
  sanitize s == s
;;

let%test "LF CR TAB preserved" =
  let s = "a\nb\rc\td" in
  sanitize s == s (* physical equality: no allocation *)
;;

(* Malformed sequences: assert the invariant (output is valid UTF-8 and the
   valid neighbours survive) rather than an exact replacement-character count,
   which follows the Stdlib decoder's maximal-subpart substitution. *)

let%test "truncated 2-byte replaced" =
  let out = sanitize "abc\xC3" in
  is_valid out && String.length out > 3 && String.sub out 0 3 = "abc"
;;

let%test "truncated 3-byte replaced" =
  let out = sanitize "x\xE2\x80" in
  is_valid out && out.[0] = 'x' && out <> "x\xE2\x80"
;;

let%test "truncated 4-byte replaced" =
  let out = sanitize "\xF0\x9F\x98" in
  is_valid out && out <> "" && out <> "\xF0\x9F\x98"
;;

let%test "invalid continuation byte" =
  (* C3 followed by 0x00 (not a continuation); NUL becomes a space. *)
  let out = sanitize "a\xC3\x00b" in
  is_valid out
  && out.[0] = 'a'
  && String.length out >= 3
  && out.[String.length out - 1] = 'b'
;;

let%test "bare continuation bytes replaced" =
  let out = sanitize "\x80\x81" in
  is_valid out && out = replacement ^ replacement
;;

let%test "0xFF invalid byte replaced" =
  let out = sanitize "ok\xFF" in
  is_valid out && out = "ok" ^ replacement
;;

let%test "0xF8 lead byte invalid" =
  let out = sanitize "\xF8\x80\x80\x80" in
  is_valid out && out <> "\xF8\x80\x80\x80" && String.length out > 0
;;

let%test "mixed valid and invalid" =
  (* "ok" + U+00E9 (C3 A9) + 0xFF (isolated invalid) + U+2713 (E2 9C 93). *)
  let out = sanitize "ok\xC3\xA9\xFF\xE2\x9C\x93" in
  is_valid out && out = "ok\xC3\xA9" ^ replacement ^ "\xE2\x9C\x93"
;;

(* Classes a byte-length check cannot reject but the Stdlib decoder does. *)

let%test "overlong encoding rejected" =
  (* 0xC0 0x80 is an overlong encoding of U+0000; structurally well-formed. *)
  let out = sanitize "\xC0\x80" in
  is_valid out && out <> "\xC0\x80"
;;

let%test "surrogate rejected" =
  (* 0xED 0xA0 0x80 encodes U+D800, a UTF-16 surrogate forbidden in UTF-8. *)
  let out = sanitize "\xED\xA0\x80" in
  is_valid out && out <> "\xED\xA0\x80"
;;

let%test "out of range code point rejected" =
  (* 0xF4 0x90 0x80 0x80 encodes U+110000, above the U+10FFFF maximum. *)
  let out = sanitize "\xF4\x90\x80\x80" in
  is_valid out && out <> "\xF4\x90\x80\x80"
;;

let%test "NUL replaced with space" = sanitize "ab\x00cd" = "ab cd"
let%test "BEL replaced with space" = sanitize "x\x07y" = "x y"
let%test "DEL replaced with space" = sanitize "a\x7Fb" = "a b"
let%test "mixed control chars" = sanitize "\x01hello\x00\nworld\x1F" = " hello \nworld "

let%test "repair keeps control characters" =
  repair_invalid_utf8 "a\x1b[0m\x00b" == "a\x1b[0m\x00b"
;;

let%test "repair replaces only the malformed bytes" =
  (* A line cut inside a Korean syllable, then control characters. *)
  repair_invalid_utf8 "\xEB\xA1\x9C\xEC\x9D\n\x1b" = "\xEB\xA1\x9C" ^ replacement ^ "\n\x1b"
;;

let%test "repair output is valid utf8" =
  is_valid (repair_invalid_utf8 "ok\xFF\xE2\x80")
;;

let%test "byte scan preserves the scalar decoder's first repair at every offset" =
  let check s =
    let first = next_replacement ~replace_controls:true s 0 in
    let expected =
      if first = String.length s then s else rewrite_from ~replace_controls:true s first
    in
    let actual = sanitize s in
    first_replacement s = first
    && String.equal actual expected
    && (first <> String.length s || actual == s)
  in
  let rec position i =
    if i = 16 then true
    else (
      let prefix = String.make i 'a' in
      let rec byte code =
        code = 256
        || (check (prefix ^ String.make 1 (Char.chr code) ^ "12345678")
            && byte (code + 1))
      in
      byte 0
      && List.for_all (fun suffix -> check (prefix ^ suffix))
           [ "한글\t\n\r😀끝"; "\xE2\x82\000끝"; "한글\xFF\x7F"
           ; "\xF0\x9F\x98"; "\xED\xA0\x80\n"; "\xC0\x80x\x01" ]
      && List.for_all
           (fun suffix -> check (prefix ^ String.make 96 'x' ^ "한글" ^ suffix))
           [ "😀😀끝"; "끝\xF0\x9F\x98"; "끝\xFF\n"; "\xC0\x80정상적인마지막" ]
      && List.for_all
           (fun len ->
              let suffix = "\xFF" ^ String.make (len - i - 4) 'x' ^ "\xF0\x9F\x98" in
              check (prefix ^ suffix))
           [ 63; 64; 65 ]
      && position (i + 1))
  in
  position 0
;;
