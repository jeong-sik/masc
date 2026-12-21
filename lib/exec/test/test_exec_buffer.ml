(* Bounded stream retention and rendering. *)

let check_eq ctx expected actual =
  Alcotest.(check string) ctx expected actual

let check_int ctx expected actual =
  Alcotest.(check int) ctx expected actual

(* Small inputs fit fully inside head_cap and render byte-identical. *)
let test_small_input_no_truncation () =
  let b = Exec_buffer.create ~head_cap:16 ~tail_cap:16 in
  Exec_buffer.add_string b "hello, world";
  check_int "total" 12 (Exec_buffer.total_bytes b);
  check_int "dropped" 0 (Exec_buffer.bytes_dropped b);
  check_eq "render" "hello, world" (Exec_buffer.render b)

(* Input exactly equal to head_cap + tail_cap — no truncation,
   separator must not appear. *)
let test_boundary_no_separator () =
  let b = Exec_buffer.create ~head_cap:4 ~tail_cap:4 in
  Exec_buffer.add_string b "aabbccdd";
  check_int "total" 8 (Exec_buffer.total_bytes b);
  check_int "dropped" 0 (Exec_buffer.bytes_dropped b);
  check_eq "render" "aabbccdd" (Exec_buffer.render b)

(* Middle elision: head, tail, and "(truncated N bytes)" separator. *)
let test_truncation_separator () =
  let b = Exec_buffer.create ~head_cap:4 ~tail_cap:4 in
  Exec_buffer.add_string b "HEADxxxxxxxxxxxxxxTAIL";
  let n = String.length "HEADxxxxxxxxxxxxxxTAIL" in
  check_int "total" n (Exec_buffer.total_bytes b);
  check_eq "head" "HEAD" (Exec_buffer.head b);
  check_eq "tail" "TAIL" (Exec_buffer.tail b);
  let expected =
    Printf.sprintf "HEAD\n...(truncated %d bytes)...\nTAIL"
      (Exec_buffer.bytes_dropped b)
  in
  check_eq "render" expected (Exec_buffer.render b)

(* Ring buffer must reflect only the most-recent tail_cap bytes even
   after many writes. *)
let test_tail_ring_rotates () =
  let b = Exec_buffer.create ~head_cap:0 ~tail_cap:5 in
  for i = 1 to 20 do
    Exec_buffer.add_string b (Printf.sprintf "%d" (i mod 10))
  done;
  check_int "total" 20 (Exec_buffer.total_bytes b);
  check_eq "last 5" "67890" (Exec_buffer.tail b)

(* 1 MB input with 512-byte caps — realistic head/tail budget. *)
let test_large_stream_caps () =
  let head_cap = 512 and tail_cap = 512 in
  let b = Exec_buffer.create ~head_cap ~tail_cap in
  let chunk = Bytes.make 4096 'x' in
  for _ = 1 to 256 do
    Exec_buffer.add_bytes b chunk 0 (Bytes.length chunk)
  done;
  check_int "total" (256 * 4096) (Exec_buffer.total_bytes b);
  check_int "head retained" head_cap
    (String.length (Exec_buffer.head b));
  check_int "tail retained" tail_cap
    (String.length (Exec_buffer.tail b));
  let drop_expected = (256 * 4096) - head_cap - tail_cap in
  check_int "dropped" drop_expected (Exec_buffer.bytes_dropped b)

(* Zero head_cap: only tail is kept. *)
let test_head_cap_zero () =
  let b = Exec_buffer.create ~head_cap:0 ~tail_cap:4 in
  Exec_buffer.add_string b "abcdefg";
  check_eq "head empty" "" (Exec_buffer.head b);
  check_eq "tail last 4" "defg" (Exec_buffer.tail b);
  check_eq "render" "\n...(truncated 3 bytes)...\ndefg" (Exec_buffer.render b)

(* Both cuts land inside a 3-byte Hangul character: the head keeps "ab"
   of "ab" ^ 2 bytes of "가", the tail keeps "cd" of 2 bytes of "다" ^ "cd",
   and the 4 split bytes join the 12 elided ones in the marker. *)
let test_cut_inside_hangul () =
  let b = Exec_buffer.create ~head_cap:4 ~tail_cap:4 in
  Exec_buffer.add_string b ("ab가" ^ "0123456789" ^ "다cd");
  check_int "dropped" 12 (Exec_buffer.bytes_dropped b);
  let rendered = Exec_buffer.render b in
  check_eq "render" "ab\n...(truncated 16 bytes)...\ncd" rendered;
  Alcotest.(check bool) "valid UTF-8" true (String.is_valid_utf_8 rendered)

(* A 4-byte emoji cut after its third byte at the head and after its first
   byte at the tail: nothing of it survives on either side. *)
let test_cut_inside_emoji () =
  let emoji = "\xF0\x9F\x98\x80" in
  let b = Exec_buffer.create ~head_cap:3 ~tail_cap:4 in
  Exec_buffer.add_string b (emoji ^ "0123456789" ^ emoji ^ "z");
  check_int "dropped" 12 (Exec_buffer.bytes_dropped b);
  check_eq "render" "\n...(truncated 18 bytes)...\nz" (Exec_buffer.render b)

(* Cuts on character boundaries trim nothing. *)
let test_cut_between_characters () =
  let b = Exec_buffer.create ~head_cap:3 ~tail_cap:3 in
  Exec_buffer.add_string b ("가" ^ "0123456789" ^ "나");
  check_eq "render" "가\n...(truncated 10 bytes)...\n나" (Exec_buffer.render b)

(* Binary output: a head of continuation bytes with no lead in reach is not
   a cut character and stays; a tail's leading continuation bytes go, and the
   marker counts them with the elided ones. *)
let test_binary_output_is_counted () =
  let b = Exec_buffer.create ~head_cap:2 ~tail_cap:5 in
  Exec_buffer.add_string b ("\x80\x80" ^ "0123456789" ^ "\x80\x80\x80\x80z");
  check_eq "render" "\x80\x80\n...(truncated 14 bytes)...\nz"
    (Exec_buffer.render b)

(* Every cut of valid UTF-8 renders valid UTF-8, whatever the caps and
   however the stream is chunked. *)
let test_every_cut_renders_valid_utf8 () =
  let text = "a가😀é나bc다\xE2\x82\xAC" ^ "xyz가나다라" in
  let len = String.length text in
  for head_cap = 0 to 12 do
    for tail_cap = 0 to 12 do
      for chunk = 1 to 5 do
        let b = Exec_buffer.create ~head_cap ~tail_cap in
        let rec feed off =
          if off < len then begin
            let n = min chunk (len - off) in
            Exec_buffer.add_string b (String.sub text off n);
            feed (off + n)
          end
        in
        feed 0;
        let rendered = Exec_buffer.render b in
        if not (String.is_valid_utf_8 rendered) then
          Alcotest.failf "head_cap=%d tail_cap=%d chunk=%d rendered %S"
            head_cap tail_cap chunk rendered
      done
    done
  done

(* Negative caps rejected. *)
let test_negative_caps_rejected () =
  (try
     let _ = Exec_buffer.create ~head_cap:(-1) ~tail_cap:4 in
     Alcotest.fail "negative head_cap not rejected"
   with Invalid_argument _ -> ());
  (try
     let _ = Exec_buffer.create ~head_cap:4 ~tail_cap:(-1) in
     Alcotest.fail "negative tail_cap not rejected"
   with Invalid_argument _ -> ())

(* add_bytes out-of-range rejected. *)
let test_add_bytes_oob () =
  let b = Exec_buffer.create ~head_cap:8 ~tail_cap:8 in
  let buf = Bytes.of_string "abcd" in
  try
    Exec_buffer.add_bytes b buf 2 10;
    Alcotest.fail "oob not rejected"
  with Invalid_argument _ -> ()

(* Compare every intermediate state with an unbounded stream. Tail reads
   can reach back into the head, straddle it, or lie entirely in the ring. *)
let test_stream_prefixes () =
  let source = Bytes.init 45 (fun i -> Char.chr (i + 33)) in
  let verify b head_cap tail_cap total =
    let head_len = min total head_cap and tail_len = min total tail_cap in
    let head = Bytes.sub_string source 0 head_len in
    let tail = Bytes.sub_string source (total - tail_len) tail_len in
    let dropped = max 0 (total - head_len - tail_len) in
    let expected =
      if dropped = 0 then Bytes.sub_string source 0 total
      else Printf.sprintf "%s\n...(truncated %d bytes)...\n%s" head dropped tail
    in
    if Exec_buffer.total_bytes b <> total || Exec_buffer.bytes_dropped b <> dropped
       || Exec_buffer.head b <> head || Exec_buffer.tail b <> tail
       || Exec_buffer.render b <> expected then
      Alcotest.failf "caps (%d,%d), prefix %d" head_cap tail_cap total
  in
  for head_cap = 0 to 12 do
    for tail_cap = 0 to 12 do
      for chunk = 1 to Bytes.length source do
        let b = Exec_buffer.create ~head_cap ~tail_cap in
        let rec feed off =
          verify b head_cap tail_cap off;
          if off < Bytes.length source then (
            let n = min chunk (Bytes.length source - off) in
            if off mod 2 = 0 then Exec_buffer.add_bytes b source off n
            else Exec_buffer.add_string b (Bytes.sub_string source off n);
            feed (off + n))
        in
        feed 0
      done
    done
  done
;;

let () =
  test_stream_prefixes ();
  test_small_input_no_truncation ();
  test_boundary_no_separator ();
  test_truncation_separator ();
  test_tail_ring_rotates ();
  test_large_stream_caps ();
  test_head_cap_zero ();
  test_cut_inside_hangul ();
  test_cut_inside_emoji ();
  test_cut_between_characters ();
  test_binary_output_is_counted ();
  test_every_cut_renders_valid_utf8 ();
  test_negative_caps_rejected ();
  test_add_bytes_oob ();
  print_endline "Exec_buffer checks passed"
