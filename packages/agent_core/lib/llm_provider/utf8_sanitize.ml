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

let codepoint_count text =
  let length = String.length text in
  let rec count offset points =
    if offset = length then Some points
    else
      let decoded = String.get_utf_8_uchar text offset in
      if Uchar.utf_decode_is_valid decoded then
        count (offset + Uchar.utf_decode_length decoded) (points + 1)
      else None
  in
  count 0 0
;;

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
