open Alcotest
module S = Secret_patterns
module R = Masc.Keeper_secret_redaction

let piece_source = function
  | S.Copied {source;_} | S.Masked {source;_} -> source

let check_coverage ~input ~first ~past pieces =
  let cursor = List.fold_left (fun cursor piece ->
    let source = piece_source piece in
    check int "contiguous source ownership" cursor source.first_byte;
    check bool "nonempty source interval" true (source.past_byte > source.first_byte);
    check bool "source interval stays in input" true (source.past_byte <= String.length input);
    (match piece with
     | S.Copied {source;text} ->
         check string "copied bytes are exactly the original bytes"
           (String.sub input source.first_byte (source.past_byte - source.first_byte)) text
     | S.Masked _ -> ());
    source.past_byte) first pieces in
  check int "complete safe-consumed range" past cursor

let masks pieces = List.filter_map (function
  | S.Copied _ -> None
  | S.Masked {source;replacement} -> Some (source.first_byte,source.past_byte,replacement)) pieces

let mask_testable = list (triple int int string)

let with_secrets secrets f =
  let base = Filename.temp_dir "redaction-source-spans-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    let files = List.mapi (fun index secret ->
      let path = Filename.concat base (string_of_int index) in
      Out_channel.with_open_bin path (fun channel -> output_string channel secret);
      path) secrets in
    let redaction = R.snapshot_with_additional_secret_files ~redact_identity_scalars:false
      ~additional_secret_files:files ~base_path:base ~keeper_name:"source-spans" in
    f redaction)

let test_named_prefix_and_unicode () =
  let prefix = "α before Authorization: " in
  let named = "Basic opaque-value" and between = "\nafter " and token = "ghp_abcDEF123" in
  let input = prefix ^ named ^ between ^ token in
  let pieces = S.redact_text_mapped input in
  let first = String.length prefix in
  let token_start = first + String.length named + String.length between in
  check string "named credential prefix survives the masking pass"
    (prefix ^ "[REDACTED]" ^ between ^ "[REDACTED]") (S.render_pieces pieces);
  check mask_testable "actual matches retain original UTF-8 byte intervals"
    [first,first + String.length named,"[REDACTED]";
     token_start,String.length input,"[REDACTED]"] (masks pieces);
  check_coverage ~input ~first:0 ~past:(String.length input) pieces;
  check string "existing API projects the same policy" (S.render_pieces pieces) (S.redact_text input)

let test_ordered_composition_and_literal_marker () =
  let prefix = "Authorization: " in
  let value = "x -----BEGIN PRIVATE KEY-----\nopaque body\n-----END PRIVATE KEY----- y" in
  let input = prefix ^ value ^ "\nnext" in
  let pieces = S.redact_text_mapped input in
  check string "the key block is masked before the enclosing header pass"
    (prefix ^ "[REDACTED]\nnext") (S.render_pieces pieces);
  check mask_testable "later match composes onto the original header value bytes"
    [String.length prefix,String.length prefix + String.length value,"[REDACTED]"] (masks pieces);
  check_coverage ~input ~first:0 ~past:(String.length input) pieces;
  let literal = "[REDACTED] ordinary" in
  let pieces = S.redact_text_mapped literal in
  check mask_testable "a literal marker is not a masking receipt" [] (masks pieces);
  check_coverage ~input:literal ~first:0 ~past:(String.length literal) pieces;
  let input = "ghp_abcdefgh" in
  let pieces = S.redact_text_mapped input
    |> S.mask_value "DACT" in
  check string "a later match inside generated text keeps exact replacement semantics"
    "[RE[REDACTED]ED]" (S.render_pieces pieces);
  check mask_testable "partial replacement matches do not duplicate source ownership"
    [0,String.length input,"[RE[REDACTED]ED]"] (masks pieces);
  check_coverage ~input ~first:0 ~past:(String.length input) pieces

let test_pem_and_ordinary_text () =
  let prefix = "before\n" and suffix = "\nafter" in
  let pem = "-----BEGIN PRIVATE KEY-----\nopaque body\n-----END PRIVATE KEY-----" in
  let input = prefix ^ pem ^ suffix in
  let pieces = S.redact_text_mapped input in
  check string "whole PEM policy remains unchanged"
    (prefix ^ "[REDACTED]" ^ suffix) (S.render_pieces pieces);
  check mask_testable "PEM span includes its markers and body"
    [String.length prefix,String.length prefix + String.length pem,"[REDACTED]"] (masks pieces);
  check_coverage ~input ~first:0 ~past:(String.length input) pieces;
  let input = "task-1234 and normal text" in
  check string "ordinary source bytes survive" input (S.render_pieces (S.redact_text_mapped input));
  check mask_testable "ordinary identifiers do not become masking events" [] (masks (S.redact_text_mapped input))

let test_exact_longest_first_and_structural_composition () =
  let secret = "shared-secret-body" in
  let longest = "before-" ^ secret ^ "-after" in
  with_secrets [secret;longest] (fun redaction ->
    let input = longest ^ " " ^ secret in
    let pieces = R.redact_text_mapped redaction input in
    check string "longest exact value is replaced before its contained value"
      "[REDACTED] [REDACTED]" (S.render_pieces pieces);
    check mask_testable "both original exact spans survive"
      [0,String.length longest,"[REDACTED]";
       String.length longest + 1,String.length input,"[REDACTED]"] (masks pieces);
    check_coverage ~input ~first:0 ~past:(String.length input) pieces;
    let prefix = "authorization: " in
    let input = prefix ^ longest in
    let pieces = R.redact_text_mapped redaction input in
    check string "structural pass retains a named prefix after exact masking"
      (prefix ^ "[REDACTED]") (S.render_pieces pieces);
    check mask_testable "exact then structural masking retains the original value range"
      [String.length prefix,String.length input,"[REDACTED]"] (masks pieces);
    check_coverage ~input ~first:0 ~past:(String.length input) pieces;
    check string "old Keeper API has identical policy" (S.render_pieces pieces) (R.redact_text redaction input))

(* What the values must come out as: each one replaced everywhere, the longest
   first, whether or not the text holds it. *)
let masked_one_value_at_a_time values text =
  List.sort_uniq (fun a b ->
    match Int.compare (String.length b) (String.length a) with
    | 0 -> String.compare b a
    | by_length -> by_length) values
  |> List.fold_left (fun text value ->
       Re.replace_string (Re.compile (Re.str value)) ~by:"[REDACTED]" text) text

let test_overlapping_values_leave_no_part_of_the_longer_one () =
  with_secrets ["abcdefgh"; "efghijklmnop"; "비밀번호-1234"] (fun redaction ->
    check string "the longer of two overlapping values is masked whole"
      "abcd[REDACTED]" (R.redact_values redaction "abcdefghijklmnop");
    check string "a value outside ASCII is found next to other characters"
      "값은 [REDACTED]입니다" (R.redact_values redaction "값은 비밀번호-1234입니다");
    check string "a value cut short at the end of the text is not one"
      "abcdefg" (R.redact_values redaction "abcdefg"));
  let marker = "[REDACTED]" in
  let check_exact redaction ~label ~input ~expected ~expected_masks =
    let pieces = R.redact_text_mapped redaction input in
    check string label expected (R.redact_values redaction input);
    check string "mapped output agrees" expected (S.render_pieces pieces);
    check mask_testable "original byte ranges" expected_masks (masks pieces);
    check_coverage ~input ~first:0 ~past:(String.length input) pieces
  in
  let longer = "long-synthetic-value" in
  let input = "zz" ^ longer in
  with_secrets [longer; "zz" ^ marker] (fun redaction ->
    check_exact redaction ~label:"a later value can match across a replacement boundary"
      ~input ~expected:marker ~expected_masks:[0,String.length input,marker]);
  with_secrets ["abcdefgh"; "bcdefghi"] (fun redaction ->
    check_exact redaction ~label:"descending byte order breaks ties before matching"
      ~input:"abcdefghi" ~expected:("a" ^ marker) ~expected_masks:[1,9,marker]);
  with_secrets ["prefix-a"; "prefix-b"] (fun redaction ->
    check_exact redaction ~label:"shared prefix and adjacent matches at both ends"
      ~input:"prefix-aprefix-aprefix-bprefix-bprefix-b"
      ~expected:(String.concat "" (List.init 5 (fun _ -> marker)))
      ~expected_masks:[0,8,marker; 8,16,marker; 16,24,marker; 24,32,marker; 32,40,marker]);
  (* A value is found wherever it starts, up to both ends of the text. *)
  let value = "Qm7-xT2_kR9w" in
  with_secrets [value] (fun redaction ->
    for before = 0 to 12 do
      for after = 0 to 12 do
        let around mark = String.make before '.' ^ mark ^ String.make after '.' in
        check string "found at any place" (around "[REDACTED]")
          (R.redact_values redaction (around value))
      done
    done);
  (* Two letters make values that overlap themselves and each other all over. *)
  let random = Random.State.make [| 20261229 |] in
  let word length = String.init length (fun _ -> if Random.State.bool random then 'a' else 'b') in
  let values = List.init 12 (fun _ -> word (8 + Random.State.int random 6)) in
  with_secrets values (fun redaction ->
    for _ = 1 to 300 do
      let text = word (Random.State.int random 120) in
      let pieces = R.redact_text_mapped redaction text in
      check string text (masked_one_value_at_a_time values text) (R.redact_values redaction text);
      check_coverage ~input:text ~first:0 ~past:(String.length text) pieces
    done)

let test_stream_watermark_across_secret_chunks () =
  let secret = "span-secret-alpha-private" in
  with_secrets [secret] (fun redaction ->
    let state = R.create_stream_state redaction in
    let first = "keep span-secret-" and second = "alpha-private tail\n" in
    let input = first ^ second in
    let held = R.redact_stream_chunk_mapped state first in
    check int "unsafe prefix is not consumed" 0 held.consumed;
    check int "unsafe prefix has no disclosed pieces" 0 (List.length held.pieces);
    let released = R.redact_stream_chunk_mapped state second in
    check int "watermark counts original bytes, not marker bytes" (String.length input) released.consumed;
    check string "joined secret is masked once" "keep [REDACTED] tail\n" (S.render_pieces released.pieces);
    check mask_testable "one span covers bytes from both input chunks"
      [5,5 + String.length secret,"[REDACTED]"] (masks released.pieces);
    check_coverage ~input ~first:0 ~past:released.consumed released.pieces;
    let next = R.redact_stream_chunk_mapped state "next\r" in
    let all_input = input ^ "next\r" in
    check_coverage ~input:all_input ~first:released.consumed ~past:next.consumed next.pieces;
    let finished = R.redact_stream_finish_mapped state in
    check int "finish after a complete record retains watermark" next.consumed finished.consumed;
    check int "no record is emitted twice" 0 (List.length finished.pieces);
    let plain = R.create_stream_state redaction in
    (* Stateful input arrives in source order, before the stream is finished. *)
    let plain_first = R.redact_stream_chunk plain first in
    let plain_second = R.redact_stream_chunk plain second in
    let plain_next = R.redact_stream_chunk plain "next\r" in
    let plain_finished = R.redact_stream_finish plain in
    check string "plain streaming is the same release projection"
      (S.render_pieces (released.pieces @ next.pieces))
      (plain_first ^ plain_second ^ plain_next ^ plain_finished))

let test_bounded_release_consumes_the_entire_crossing_secret () =
  List.iter (fun secret -> with_secrets [secret] (fun redaction ->
    let input = String.make 4_090 'x' ^ secret ^ String.make 5_000 'y' in
    let state = R.create_stream_state redaction in
    let first = R.redact_stream_chunk_mapped state input in
    check int "actual consumed cursor passes the nominal cut through a complete secret"
      (4_090 + String.length secret) first.consumed;
    check mask_testable "crossing exact secret owns its complete source range"
      [4_090,4_090 + String.length secret,"[REDACTED]"] (masks first.pieces);
    check_coverage ~input ~first:0 ~past:first.consumed first.pieces;
    let tail = R.redact_stream_finish_mapped state in
    check_coverage ~input ~first:first.consumed ~past:tail.consumed tail.pieces;
    check int "finish consumes every source byte" (String.length input) tail.consumed;
    check string "bounded masking does not lose ordinary suffixes"
      (String.make 4_090 'x' ^ "[REDACTED]" ^ String.make 5_000 'y')
      (S.render_pieces (first.pieces @ tail.pieces))))
    ["bounded.flush.secret.value"; String.make 9_000 's']

let test_utf8_chunk_and_bounded_release () =
  let input = "가나다\n" in
  let state = R.create_stream_state R.empty in
  let first = R.redact_stream_chunk_mapped state (String.sub input 0 4) in
  check int "a split codepoint remains held" 0 first.consumed;
  let second = R.redact_stream_chunk_mapped state (String.sub input 4 (String.length input - 4)) in
  check_coverage ~input ~first:0 ~past:second.consumed second.pieces;
  check string "UTF-8 bytes rejoin exactly" input (S.render_pieces second.pieces);
  let input = String.concat "" (List.init 10_000 (fun _ -> "가")) in
  let state = R.create_stream_state R.empty in
  let first = R.redact_stream_chunk_mapped state input in
  check bool "long Unicode record is released before finish" true (first.consumed > 0);
  List.iter (fun piece ->
    let source = piece_source piece in
    check int "bounded start is a codepoint boundary" 0 (source.first_byte mod 3);
    check int "bounded end is a codepoint boundary" 0 (source.past_byte mod 3)) first.pieces;
  let tail = R.redact_stream_finish_mapped state in
  check_coverage ~input ~first:0 ~past:first.consumed first.pieces;
  check_coverage ~input ~first:first.consumed ~past:tail.consumed tail.pieces;
  check string "all Unicode survives bounded releases" input (S.render_pieces (first.pieces @ tail.pieces))

let test_token_incremental_source_spans_and_utf8 () =
  (* Korean prose without newline emits incrementally with exact contiguous spans *)
  let korean = "가나다" in
  let state = R.create_stream_state ~mode:R.Token_incremental R.empty in
  let pieces = ref [] in
  let cursor = ref 0 in
  for i = 0 to String.length korean - 1 do
    let rel = R.redact_stream_chunk_mapped state (String.make 1 korean.[i]) in
    check_coverage ~input:korean ~first:!cursor ~past:rel.consumed rel.pieces;
    List.iter (fun piece ->
      let text = match piece with S.Copied {text;_} -> text | S.Masked {replacement;_} -> replacement in
      check bool "each incremental piece is valid UTF-8" true (String.is_valid_utf_8 text))
      rel.pieces;
    cursor := rel.consumed;
    pieces := !pieces @ rel.pieces
  done;
  let tail = R.redact_stream_finish_mapped state in
  check_coverage ~input:korean ~first:!cursor ~past:tail.consumed tail.pieces;
  check int "all UTF-8 bytes consumed" (String.length korean) tail.consumed;
  check string "UTF-8 roundtrips identically" korean (S.render_pieces (!pieces @ tail.pieces));
  (* Split secret across chunks: safe prefix releases immediately, secret span stays atomic *)
  let secret = "span-secret-alpha-private" in
  with_secrets [secret] (fun redaction ->
    let state = R.create_stream_state ~mode:R.Token_incremental redaction in
    let first = "keep span-secret-" and second = "alpha-private tail" in
    let input = first ^ second in
    let r1 = R.redact_stream_chunk_mapped state first in
    check int "safe prefix before potential secret is consumed immediately" 5 r1.consumed;
    check string "safe prefix rendered immediately" "keep " (S.render_pieces r1.pieces);
    check_coverage ~input ~first:0 ~past:r1.consumed r1.pieces;
    let r2 = R.redact_stream_chunk_mapped state second in
    check int "completed secret and safe tail consumed immediately without newline"
      (String.length input) r2.consumed;
    check_coverage ~input ~first:r1.consumed ~past:r2.consumed r2.pieces;
    check mask_testable "split secret owns one contiguous source span"
      [5, 5 + String.length secret, "[REDACTED]"] (masks (r1.pieces @ r2.pieces));
    check string "rendered matches redact_text"
      (R.redact_text redaction input) (S.render_pieces (r1.pieces @ r2.pieces));
    let fin = R.redact_stream_finish_mapped state in
    check int "finish emits nothing extra" 0 (List.length fin.pieces));
  (* Exhaustive 1-byte split matches redact_text_mapped spans for PEM inside header *)
  let prefix = "Authorization: " in
  let value =
    "x -----BEGIN " ^ "PRIVATE KEY-----\nopaque body\n-----END " ^ "PRIVATE KEY----- y"
  in
  let input = prefix ^ value ^ "\nnext" in
  let state = R.create_stream_state ~mode:R.Token_incremental R.empty in
  let all_pieces = ref [] in
  let prev = ref 0 in
  for i = 0 to String.length input - 1 do
    let rel = R.redact_stream_chunk_mapped state (String.make 1 input.[i]) in
    check_coverage ~input ~first:!prev ~past:rel.consumed rel.pieces;
    prev := rel.consumed;
    all_pieces := !all_pieces @ rel.pieces
  done;
  let fin = R.redact_stream_finish_mapped state in
  check_coverage ~input ~first:!prev ~past:fin.consumed fin.pieces;
  all_pieces := !all_pieces @ fin.pieces;
  check mask_testable "1-byte incremental spans match whole-text PEM+header composition"
    (masks (S.redact_text_mapped input)) (masks !all_pieces);
  check string "1-byte incremental output matches redact_text"
    (S.redact_text input) (S.render_pieces !all_pieces)

(* A character outside ASCII written right against a token, with no space
   between. Behind it: an ellipsis, a Korean particle, a middle dot, an
   accented letter. In front of it: characters that end in the three bytes
   Latin-1 has letters for (0xB5, 0xAA, 0xBA). The token is masked and the
   character stays whole, in one pass and when the text arrives byte by byte. *)
let test_a_character_right_against_a_token () =
  let tokens =
    [ "sk-abc-123"; "sk-" ^ "ant-api03-ab_cd-ef_12"; "sk_" ^ "test_abc123"; "xoxb-" ^ "1-abc"
    ; "ghp_abcDEF123"; "mpat_id.0af3"; "AKIA" ^ "IOSFODNN7EXAMPLE"; "ASIA" ^ "IOSFODNN7EXAMPLE" ]
  in
  let in_front = [ "값 "; "통"; "ª"; "º" ] in
  let behind = [ "…"; "이에요"; "·끝"; "é"; "“인용”" ] in
  let byte_by_byte redaction input =
    let state = R.create_stream_state ~mode:R.Token_incremental redaction in
    let streamed = List.concat_map (fun byte ->
      (R.redact_stream_chunk_mapped state (String.make 1 byte)).pieces)
      (List.of_seq (String.to_seq input)) in
    S.render_pieces (streamed @ (R.redact_stream_finish_mapped state).pieces)
  in
  List.iter (fun token ->
    List.iter (fun front ->
      List.iter (fun text ->
        let label = front ^ token ^ text in
        let input = label ^ "\n" in
        let expected = front ^ "[REDACTED]" ^ text ^ "\n" in
        let first = String.length front in
        check string (label ^ " in one pass") expected (S.redact_text input);
        check mask_testable (label ^ " owns the token's own bytes")
          [first, first + String.length token, "[REDACTED]"] (masks (S.redact_text_mapped input));
        check string (label ^ " byte by byte") expected (byte_by_byte R.empty input))
        behind)
      in_front)
    tokens;
  let header = "통Authorization: " in
  check string "a header name behind a character" (header ^ "[REDACTED]\n")
    (S.redact_text (header ^ "Basic opaque-value\n"));
  (* An exact value is matched on its own bytes, Korean ones included. *)
  let secret = "비밀-문구-하나-둘" in
  with_secrets [ secret ] (fun redaction ->
    let input = "암호는 " ^ secret ^ "이에요\n" and expected = "암호는 [REDACTED]이에요\n" in
    check string "a Korean exact value in one pass" expected (R.redact_text redaction input);
    check string "a Korean exact value byte by byte" expected (byte_by_byte redaction input))

let () = run "redaction source spans" ["source authority",[
  test_case "named prefix and Unicode byte offsets" `Quick test_named_prefix_and_unicode;
  test_case "ordered replacements and literal markers" `Quick test_ordered_composition_and_literal_marker;
  test_case "PEM range and ordinary text policy" `Quick test_pem_and_ordinary_text;
  test_case "longest exact match and structural composition" `Quick test_exact_longest_first_and_structural_composition;
  test_case "overlapping exact values" `Quick test_overlapping_values_leave_no_part_of_the_longer_one;
  test_case "stream watermark and split secret" `Quick test_stream_watermark_across_secret_chunks;
  test_case "bounded exact matches advance the actual cursor" `Quick test_bounded_release_consumes_the_entire_crossing_secret;
  test_case "UTF-8 chunk ownership and bounded release" `Quick test_utf8_chunk_and_bounded_release;
  test_case "token incremental spans, UTF-8, and PEM+header composition" `Quick test_token_incremental_source_spans_and_utf8;
  test_case "a character right against a token" `Quick test_a_character_right_against_a_token]]
