(* Vision_artifact_store tests: a file named by the hash of its bytes loads by
   that hash, and anything else is a typed error. *)

module S = Multimodal.Vision_artifact_store

(* Deterministic per-run unique dir (no Random; pid + counter isolates runs). *)
let counter = ref 0

let temp_dir () =
  incr counter;
  Filename.concat
    (Filename.get_temp_dir_name ())
    (Printf.sprintf "vas_test_%d_%d" (Unix.getpid ()) !counter)

let ok = function
  | Ok v -> v
  | Error e -> failwith e

(* Write [bytes] under the name [load] looks for. *)
let put ~dir bytes =
  let sha256 = Agent_core_sha256.digest_string bytes in
  Fs_compat.mkdir_p dir;
  Out_channel.with_open_bin
    (Filename.concat dir (Agent_core_sha256.to_hex sha256))
    (fun oc -> output_string oc bytes);
  sha256

let loaded ~dir sha256 = ok (Result.map_error S.load_error_to_string (S.load ~dir sha256))

(* Arbitrary binary bytes load losslessly. *)
let test_round_trip () =
  let dir = temp_dir () in
  let bytes = "\x89PNG\r\n\x1a\n\x00\xffbinary\x00\x00bytes\xfe" in
  let h = put ~dir bytes in
  assert (String.equal (loaded ~dir h) bytes)

(* an unknown digest is a typed Error, not a crash or empty success. *)
let test_missing_is_error () =
  let dir = temp_dir () in
  match S.load ~dir (Agent_core_sha256.digest_string "never stored") with
  | Error (S.Missing_artifact _) -> ()
  | Error _ -> assert false
  | Ok _ -> assert false

(* a tampered file (bytes no longer hash to its name) is rejected on read. *)
let test_corruption_detected () =
  let dir = temp_dir () in
  let h = put ~dir "original" in
  let path = Filename.concat dir (Agent_core_sha256.to_hex h) in
  let oc = open_out_bin path in
  output_string oc "tampered-content";
  close_out oc;
  match S.load ~dir h with
  | Error (S.Hash_mismatch _) -> ()
  | Error _ -> assert false
  | Ok _ -> assert false

let test_unreadable_is_not_missing () =
  let dir = temp_dir () in
  ignore (put ~dir "seed");
  let sha256 = Agent_core_sha256.digest_string "a folder stands in its place" in
  Unix.mkdir (Filename.concat dir (Agent_core_sha256.to_hex sha256)) 0o700;
  match S.load ~dir sha256 with
  | Error (S.Read_failed _) -> ()
  | Error _ | Ok _ -> assert false

let frames_dir dir = Filename.concat dir "frames"

let test_load_finds_in_frames_subdir () =
  let dir = temp_dir () in
  let h = put ~dir:(frames_dir dir) "lane screenshot bytes" in
  match S.load ~dir h with
  | Ok bytes -> assert (bytes = "lane screenshot bytes")
  | Error err -> failwith (S.load_error_to_string err)

let test_load_uses_verified_frame_when_root_is_corrupt () =
  let dir = temp_dir () in
  let bytes = "captured frame" in
  let h = put ~dir bytes in
  assert (Agent_core_sha256.equal (put ~dir:(frames_dir dir) bytes) h);
  Out_channel.with_open_bin (Filename.concat dir (Agent_core_sha256.to_hex h)) (fun oc ->
    output_string oc "corrupt root");
  match S.load ~dir h with
  | Ok loaded -> assert (String.equal loaded bytes)
  | Error err -> failwith (S.load_error_to_string err)

let () =
  test_round_trip ();
  test_missing_is_error ();
  test_unreadable_is_not_missing ();
  test_corruption_detected ();
  test_load_finds_in_frames_subdir ();
  test_load_uses_verified_frame_when_root_is_corrupt ();
  print_endline "test_vision_artifact_store: all assertions passed"
