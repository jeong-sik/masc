open Agent_core_test_deps
open Llm_provider
open Utf8_sanitize

let replacement = "\xEF\xBF\xBD"

(* UTF-8 for U+FFFD *)

(** Every sanitized output is, by construction, valid UTF-8. *)
let is_valid out = String.is_valid_utf_8 out

let one_character_at_a_time s =
  let out = Buffer.create (String.length s) in
  let rec go i =
    if i < String.length s
    then (
      let decoded = String.get_utf_8_uchar s i in
      let length = Uchar.utf_decode_length decoded in
      (match s.[i] with
       | '\t' | '\n' | '\r' -> Buffer.add_char out s.[i]
       | '\000' .. '\031' | '\127' -> Buffer.add_char out ' '
       | _ when Uchar.utf_decode_is_valid decoded -> Buffer.add_substring out s i length
       | _ -> Buffer.add_string out replacement);
      go (i + length))
  in
  go 0;
  Buffer.contents out
;;

let rules =
  [ holds "ascii only unchanged" (fun () ->
      let s = "Hello, world 123" in
      sanitize s == s
      (* physical equality: no allocation *))
  ; holds "valid utf8 korean unchanged" (fun () ->
      let s = "\xED\x95\x9C\xEA\xB5\xAD\xEC\x96\xB4" in
      (* "한국어" *)
      sanitize s == s)
  ; holds "valid utf8 emoji unchanged" (fun () ->
      let s = "\xF0\x9F\x98\x80" in
      (* U+1F600 grinning face *)
      sanitize s == s)
  ; holds "empty string" (fun () ->
      let s = "" in
      sanitize s == s)
  ; holds "LF CR TAB preserved" (fun () ->
      let s = "a\nb\rc\td" in
      sanitize s == s
      (* physical equality: no allocation *))
  (* Malformed sequences: assert the invariant (output is valid UTF-8 and the
     valid neighbours survive) rather than an exact replacement-character count,
     which follows the Stdlib decoder's maximal-subpart substitution. *)
  ; holds "truncated 2-byte replaced" (fun () ->
      let out = sanitize "abc\xC3" in
      is_valid out && String.length out > 3 && String.sub out 0 3 = "abc")
  ; holds "truncated 3-byte replaced" (fun () ->
      let out = sanitize "x\xE2\x80" in
      is_valid out && out.[0] = 'x' && out <> "x\xE2\x80")
  ; holds "truncated 4-byte replaced" (fun () ->
      let out = sanitize "\xF0\x9F\x98" in
      is_valid out && out <> "" && out <> "\xF0\x9F\x98")
  ; holds "invalid continuation byte" (fun () ->
      (* C3 followed by 0x00 (not a continuation); NUL becomes a space. *)
      let out = sanitize "a\xC3\x00b" in
      is_valid out
      && out.[0] = 'a'
      && String.length out >= 3
      && out.[String.length out - 1] = 'b')
  ; holds "bare continuation bytes replaced" (fun () ->
      let out = sanitize "\x80\x81" in
      is_valid out && out = replacement ^ replacement)
  ; holds "0xFF invalid byte replaced" (fun () ->
      let out = sanitize "ok\xFF" in
      is_valid out && out = "ok" ^ replacement)
  ; holds "0xF8 lead byte invalid" (fun () ->
      let out = sanitize "\xF8\x80\x80\x80" in
      is_valid out && out <> "\xF8\x80\x80\x80" && String.length out > 0)
  ; holds "mixed valid and invalid" (fun () ->
      (* "ok" + U+00E9 (C3 A9) + 0xFF (isolated invalid) + U+2713 (E2 9C 93). *)
      let out = sanitize "ok\xC3\xA9\xFF\xE2\x9C\x93" in
      is_valid out && out = "ok\xC3\xA9" ^ replacement ^ "\xE2\x9C\x93")
  (* Classes a byte-length check cannot reject but the Stdlib decoder does. *)
  ; holds "overlong encoding rejected" (fun () ->
      (* 0xC0 0x80 is an overlong encoding of U+0000; structurally well-formed. *)
      let out = sanitize "\xC0\x80" in
      is_valid out && out <> "\xC0\x80")
  ; holds "surrogate rejected" (fun () ->
      (* 0xED 0xA0 0x80 encodes U+D800, a UTF-16 surrogate forbidden in UTF-8. *)
      let out = sanitize "\xED\xA0\x80" in
      is_valid out && out <> "\xED\xA0\x80")
  ; holds "out of range code point rejected" (fun () ->
      (* 0xF4 0x90 0x80 0x80 encodes U+110000, above the U+10FFFF maximum. *)
      let out = sanitize "\xF4\x90\x80\x80" in
      is_valid out && out <> "\xF4\x90\x80\x80")
  ; holds "NUL replaced with space" (fun () ->
      sanitize "ab\x00cd" = "ab cd")
  ; holds "BEL replaced with space" (fun () ->
      sanitize "x\x07y" = "x y")
  ; holds "DEL replaced with space" (fun () ->
      sanitize "a\x7Fb" = "a b")
  ; holds "mixed control chars" (fun () ->
      sanitize "\x01hello\x00\nworld\x1F" = " hello \nworld ")
  ; holds "repair keeps control characters" (fun () ->
      repair_invalid_utf8 "a\x1b[0m\x00b" == "a\x1b[0m\x00b")
  ; holds "repair replaces only the malformed bytes" (fun () ->
      (* A line cut inside a Korean syllable, then control characters. *)
      repair_invalid_utf8 "\xEB\xA1\x9C\xEC\x9D\n\x1b" = "\xEB\xA1\x9C" ^ replacement ^ "\n\x1b")
  ; holds "repair output is valid utf8" (fun () ->
      is_valid (repair_invalid_utf8 "ok\xFF\xE2\x80"))
  ; holds "the byte scan answers what decoding one character at a time does" (fun () ->
      let agrees s =
        let cleaned = sanitize s in
        let expected = one_character_at_a_time s in
        String.equal cleaned expected && (not (String.equal s expected) || cleaned == s)
      in
      let suffixes =
        List.init 256 (fun code -> String.make 1 (Char.chr code) ^ "12345678")
        @ [ "한글\t\n\r😀끝"
          ; "\xE2\x82\000끝"
          ; "한글\xFF\x7F"
          ; "\xF0\x9F\x98"
          ; "\xED\xA0\x80\n"
          ; "\xC0\x80x\x01"
          ]
        @ List.map
            (fun tail -> String.make 96 'x' ^ "한글" ^ tail)
            [ "😀😀끝"; "끝\xF0\x9F\x98"; "끝\xFF\n"; "\xC0\x80정상적인마지막" ]
        @ List.map (fun len -> "\xFF" ^ String.make len 'x' ^ "\xF0\x9F\x98") [ 44; 59; 60; 61 ]
      in
      (* The scan reads eight bytes at a time, so every offset in two words. *)
      List.for_all
        (fun offset ->
           List.for_all (fun suffix -> agrees (String.make offset 'a' ^ suffix)) suffixes)
        (List.init 16 Fun.id))
  ]
;;

let suites = [ "utf8_sanitize", rules ]
