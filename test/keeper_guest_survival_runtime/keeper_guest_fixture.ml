open Alcotest

let write path content = Out_channel.with_open_bin path (fun output -> output_string output content)
let read path = In_channel.with_open_bin path In_channel.input_all
let json path = Yojson.Safe.from_string (read path)
let save_json path value = write path (Yojson.Safe.to_string value)
let strings values = `List (List.map (fun value -> `String value) values)
let field key = function `Assoc fields -> List.assoc key fields | _ -> fail "expected object"
let text = function `String value -> value | _ -> fail "expected string"
let value = function Ok value -> value | Error detail -> fail detail

let keeper = "guest-survival-fixture"
let backend = Masc.Keeper_microvm_backend.Apple_container
let fixture_effect_stderr = "fixture-private-helper-stderr"
let fixture_maintenance_stdout = "fixture-private-maintenance-stdout"
let fixture_maintenance_secret = "opaque-audit-fixture-credential"
let fixture_maintenance_refusal =
  "fixture maintenance refused " ^ String.make 1100 'x'
  ^ " Authorization: Bearer " ^ fixture_maintenance_secret

let image_digest = "sha256:" ^ String.make 64 'a'
let another_build_agent = "agent-of-another-build"

(* These directories model the two named volumes. The production cleanup and
   scan scripts run over this test-owned work tree; build effects retain their
   guest-visible link targets while their directories live under [root]. *)
let fixture_work_root root = Filename.concat (Filename.concat root "guest-work") keeper
let fixture_build_root root = Filename.concat root "guest-build"
let models_build_filesystem root = Sys.file_exists (Filename.concat root "model-build-filesystem")

let fixture_build_target root target =
  match String.split_on_char '/' target with
  | [""; "masc-build"; leaf] when leaf <> "" && leaf <> "." && leaf <> ".." ->
    Filename.concat (fixture_build_root root) leaf
  | _ -> fail "fixture received an invalid build target"

(* The discard default comes in as an argument: reading the [discard-absent]
   marker here would couple the fresh-image encoding to write order, which is
   how a seeded [discard-absent] test used to silently get a discard-set
   image. *)
let create_fake_volume_image ~root ~discard_absent name =
  let bytes = Bytes.make 2048 '\000' in
  Bytes.set_uint16_le bytes (1024 + 0x38) 0xEF53;
  Bytes.set_int32_le bytes (1024 + 0x100) (if discard_absent then 0l else 0x0400l);
  write (Filename.concat root (name ^ ".img")) (Bytes.to_string bytes)
