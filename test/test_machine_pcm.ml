module Ring = Masc_byte_ring
module Pcm = Machine_pcm

let expect = Alcotest.(check string)
let bytes s = Bytes.of_string s

let newest limit stream =
  let length = String.length stream in
  let keep = min length limit in
  String.sub stream (length - keep) keep

let changing_limit () =
  let ring = Ring.create () and model = ref "" in
  let random = Random.State.make [| 53; 89 |] in
  let draw n = Random.State.int random n in
  for i = 0 to 4095 do
    let limit = if i mod 103 = 0 then Sys.max_string_length else draw 129 in
    let len = draw 180 and pos = draw 10 in
    let src = Bytes.init (len + pos + 1) (fun _ -> Char.chr (draw 256)) in
    model := newest limit (!model ^ Bytes.sub_string src pos len);
    Ring.append ring ~limit src ~pos ~len;
    Bytes.fill src 0 (Bytes.length src) '\000';
    let out = Bytes.make (Ring.length ring + 2) '!' in
    Ring.blit ring out 1;
    if Bytes.to_string out <> "!" ^ !model ^ "!" || Ring.contents ring <> !model then
      Alcotest.failf "iteration %d limit=%d pos=%d len=%d" i limit pos len
  done

let aligned_suffix () =
  let ring = Ring.create ~capacity:5 () in
  let add text = Ring.append ring ~limit:5 (bytes text) ~pos:0 ~len:(String.length text) in
  let keep max_bytes = Ring.keep_suffix ring ~max_bytes ~skip:(Char.equal '.') in
  add "xx..";
  add "..z";
  keep 5;
  expect "skip across the wrap" "z" (Ring.contents ring);
  add ".abc";
  keep 4;
  expect "cut then skip" "abc" (Ring.contents ring);
  (match keep (-1) with
   | () -> Alcotest.fail "negative limit accepted"
   | exception Invalid_argument _ -> expect "unchanged" "abc" (Ring.contents ring));
  keep 0;
  expect "discard all" "" (Ring.contents ring);
  add ".....";
  keep max_int;
  expect "all skipped" "" (Ring.contents ring);
  add "ok";
  expect "reuse" "ok" (Ring.contents ring)

let invalid_slice () =
  let ring = Ring.create () in
  Ring.append ring ~limit:4 (bytes "abc") ~pos:0 ~len:3;
  let attempt pos len limit =
    match Ring.append ring ~limit (bytes "xyz") ~pos ~len with
    | () -> Alcotest.fail "invalid slice accepted"
    | exception Invalid_argument _ -> expect "unchanged" "abc" (Ring.contents ring) in
  attempt 1 3 0;
  attempt 0 (-1) 7;
  attempt max_int 1 2;
  attempt 0 0 (-1);
  attempt 0 0 max_int

let create () = Pcm.create ~clip:(fun ~first_sample ~pcm -> first_sample, pcm)
let check_clip = Alcotest.(check (pair int string))

let sealing () =
  let recorder = create () in
  let add keep s = Pcm.record recorder ~keep (bytes s) in
  add (Some 3) "00112233";
  add (Some 3) "44";
  let sealed = Pcm.seal recorder ~count:1 in
  check_clip "wrapped" (2, "223344") sealed;
  add (Some 3) "5566778899aa";
  check_clip "same mark does not take more samples" sealed (Pcm.seal recorder ~count:1);
  check_clip "next mark shows gap" (8, "8899aa") (Pcm.seal recorder ~count:2);
  check_clip "the first recording is immutable" (2, "223344") sealed;
  add None "bbcc";
  add (Some 0) "dd";
  check_clip "muted" (14, "") (Pcm.seal recorder ~count:3);
  add (Some (-1)) "ee";
  add (Some max_int) "ff";
  add None "gghh";
  check_clip "no resurrection" (15, "ffgghh") (Pcm.seal recorder ~count:4)

let malformed () =
  let recorder = create () in
  Pcm.record recorder ~keep:None (bytes "ab");
  (match Pcm.record recorder ~keep:(Some 0) (bytes "c") with
   | () -> Alcotest.fail "partial sample accepted"
   | exception Invalid_argument _ -> ());
  check_clip "rejected input does not discard a recording" (0, "ab") (Pcm.seal recorder ~count:0)

let independent () =
  let record value () =
    let recorder = create () in
    let input = Bytes.make 10 value in
    for _i = 1 to 2000 do Pcm.record recorder ~keep:(Some 23) input done;
    Pcm.seal recorder ~count:1 in
  let left = Domain.spawn (record 'a') in
  let right = record 'b' () in
  check_clip "first recorder" (9977, String.make 46 'a') (Domain.join left);
  check_clip "second recorder" (9977, String.make 46 'b') right

let () = Alcotest.run "machine PCM" [
  "ring", [
    Alcotest.test_case "changing limits, slices and wraps" `Quick changing_limit;
    Alcotest.test_case "skip a prefix in a bounded suffix" `Quick aligned_suffix;
    Alcotest.test_case "invalid input is atomic" `Quick invalid_slice;
  ];
  "recording", [
    Alcotest.test_case "positions and repeated observations" `Quick sealing;
    Alcotest.test_case "incomplete samples" `Quick malformed;
    Alcotest.test_case "independent recorders" `Quick independent;
  ];
]
