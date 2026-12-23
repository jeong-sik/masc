module M = Dos_lane
module W = Machine_worker_observation
module Fit = W.Make (M)
module P = Machine_observation_packet
module Rpc = Mcp_protocol.Jsonrpc

let ok = function Ok x -> x | Error message -> Alcotest.fail message
let mark : M.change_mark = { incarnation = "first"; count = 0 }
let packet = `Assoc ["rows", `List [`Assoc [
  "id", `String "machine"; "evidence", `List [];
  "fields", `Assoc ["machine_live", `Assoc ["source", `String "recording"]]]]]

let wire_size result =
  let result = Mcp_protocol.Mcp_types.tool_result_to_yojson result in
  String.length (Yojson.Safe.to_string (Rpc.make_response_json ~id:(Rpc.Int min_int) ~result) ^ "\n")

let clip ~first samples : M.sound_clip =
  { origin = 0; rate = Dos_audio.opl2_rate; first_sample = first;
    pcm = String.make (P.Wav.bytes_per_sample * samples) 'x' }

let suffix (clip : M.sound_clip) samples =
  let skip = M.sound_samples clip - samples in
  { clip with first_sample = clip.first_sample + skip;
              pcm = String.sub clip.pcm (skip * P.Wav.bytes_per_sample) (samples * P.Wav.bytes_per_sample) }

let measured (clip : M.sound_clip) =
  let range : P.Sound.range =
    { origin = clip.origin; first_sample = clip.first_sample;
      rate = clip.rate; samples = M.sound_samples clip } in
  let sound = ok (P.Sound.recorded range ~wav:(M.sound_wav clip)) in
  W.json_response (ok (P.encode ~sound ~screen:None packet)) |> wire_size

let observer max_reply_bytes =
  let kept = ref None in
  let run task =
    let result = task () in
    kept := Result.to_option (Result.map fst result);
    result in
  let observe = Fit.create ~max_reply_bytes ~run in
  fun mark clip ->
    match observe ~screen:None packet (Some (mark, clip)) with
    | Error _ -> None
    | Ok answer ->
        if wire_size answer > max_reply_bytes then Alcotest.fail "oversized observation";
        !kept

(* Directly encode every possible suffix, including the silent tail.
   Test both sides of every boundary without assuming sizes are monotone. *)
let compare_all clip =
  let sizes = Array.init (M.sound_samples clip + 1) (fun k -> measured (suffix clip k)) in
  let inspect limit =
    let expected = ref None in
    Array.iteri (fun k bytes -> if bytes <= limit then expected := Some k) sizes;
    let actual = observer limit mark clip in
    Alcotest.(check (option int)) "longest suffix" !expected (Option.map M.sound_samples actual);
    Option.iter (fun kept ->
      let expected = suffix clip (M.sound_samples kept) in
      if kept <> expected then Alcotest.fail "the newest samples and their offset must be preserved") actual in
  Array.iter (fun size -> inspect size; inspect (size - 1)) sizes

let boundaries () =
  List.iter (fun first -> compare_all (clip ~first 161)) [0; 97; 999; 10_000];
  let tone = clip ~first:0 11 in
  compare_all { tone with pcm = tone.pcm ^ String.make (150 * P.Wav.bytes_per_sample) '\000' }

let repeated_mark () =
  let original = clip ~first:10 100 in
  let observe = observer (measured (suffix original 25)) in
  let kept = Option.get (observe mark original) in
  let later = clip ~first:900 1 in
  let check expected next candidate = Alcotest.(check bool) "retained clip" true
    (Option.equal (=) (Some expected) (observe next candidate)) in
  check kept mark later;
  let restarted = {mark with incarnation = "second"} in
  check later restarted later;
  let moved = clip ~first:901 3 in
  check moved {restarted with count = 1} moved

let limits () =
  Alcotest.(check bool) "no overflow at max_int" true (W.most_samples ~max_reply_bytes:max_int > 0);
  let invalid = clip ~first:max_int 1 in
  Alcotest.(check bool) "sample counter overflow refused" true
    (Option.is_none (observer max_int mark invalid));
  let observe = Fit.create ~max_reply_bytes:1 ~run:(fun f -> f ()) in
  Alcotest.(check bool) "a screen-only reply must also fit" true
    (Result.is_error (observe ~screen:None packet None))

let () =
  Alcotest.run "machine worker observation" [ "frame", [
    Alcotest.test_case "all suffixes and decimal boundaries" `Quick boundaries;
    Alcotest.test_case "a recording belongs to one incarnation and count" `Quick repeated_mark;
    Alcotest.test_case "frame and counter limits" `Quick limits;
  ] ]
