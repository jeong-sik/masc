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
  let handle = Agent_core_sha256.(digest_string bytes |> to_hex) in
  Fs_compat.mkdir_p dir;
  Out_channel.with_open_bin (Filename.concat dir handle) (fun oc -> output_string oc bytes);
  S.of_string handle

let loaded ~dir handle = ok (Result.map_error S.load_error_to_string (S.load ~dir handle))

(* Arbitrary binary bytes load losslessly. *)
let test_round_trip () =
  let dir = temp_dir () in
  let bytes = "\x89PNG\r\n\x1a\n\x00\xffbinary\x00\x00bytes\xfe" in
  let h = put ~dir bytes in
  assert (String.equal (loaded ~dir h) bytes)

(* the handle survives a string round-trip (what a checkpoint persists) and the
   reconstructed handle still loads the original bytes. *)
let test_persisted_handle_reload () =
  let dir = temp_dir () in
  let bytes = "durable-across-checkpoint" in
  let persisted = S.to_string (put ~dir bytes) in
  assert (String.equal (loaded ~dir (S.of_string persisted)) bytes)

(* an unknown handle is a typed Error, not a crash or empty success. *)
let test_missing_is_error () =
  let dir = temp_dir () in
  let bogus = S.of_string (String.make 64 'a') in
  match S.load ~dir bogus with
  | Error (S.Missing_artifact _) -> ()
  | Error _ -> assert false
  | Ok _ -> assert false

(* a tampered file (bytes no longer hash to the handle) is rejected on read. *)
let test_corruption_detected () =
  let dir = temp_dir () in
  let h = put ~dir "original" in
  let path = Filename.concat dir (S.to_string h) in
  let oc = open_out_bin path in
  output_string oc "tampered-content";
  close_out oc;
  match S.load ~dir h with
  | Error (S.Hash_mismatch _) -> ()
  | Error _ -> assert false
  | Ok _ -> assert false

(* a malformed handle (path-traversal, non-hex, wrong length, uppercase) is
   rejected by the SHAPE guard before any filesystem access — fail closed, no
   read outside [dir]. Asserting the error is specifically [Malformed_handle]
   (not just any Error) pins the guard: with [is_canonical] removed, a traversal
   handle falls through to a not-found / hash-mismatch error instead, and this
   test goes red. The dir is seeded so a non-guarded load would actually reach
   the filesystem. *)
let test_malformed_handle_rejected () =
  let dir = temp_dir () in
  ignore (put ~dir "seed so dir exists");
  List.iter
    (fun bad ->
      match S.load ~dir (S.of_string bad) with
      | Error (S.Malformed_handle _) -> ()
      | Error _ -> assert false
      | Ok _ -> assert false)
    [ "../../etc/passwd";
      "/etc/passwd";
      "a/b";
      "not-hex-string";
      "";
      String.make 63 'a';
      (* one short *)
      String.make 65 'a';
      (* one long *)
      String.make 64 'A' (* uppercase: not canonical *) ]

let test_unreadable_is_not_missing () =
  let dir = temp_dir () in
  ignore (put ~dir "seed");
  let handle = String.make 64 'b' in
  Unix.mkdir (Filename.concat dir handle) 0o700;
  match S.load ~dir (S.of_string handle) with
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
  assert (S.to_string (put ~dir:(frames_dir dir) bytes) = S.to_string h);
  Out_channel.with_open_bin (Filename.concat dir (S.to_string h)) (fun oc ->
    output_string oc "corrupt root");
  match S.load ~dir h with
  | Ok loaded -> assert (String.equal loaded bytes)
  | Error err -> failwith (S.load_error_to_string err)

let () =
  test_round_trip ();
  test_persisted_handle_reload ();
  test_missing_is_error ();
  test_unreadable_is_not_missing ();
  test_corruption_detected ();
  test_malformed_handle_rejected ();
  test_load_finds_in_frames_subdir ();
  test_load_uses_verified_frame_when_root_is_corrupt ();
  print_endline "test_vision_artifact_store: all assertions passed"
