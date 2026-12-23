open Masc
module Owner = Lane_addon_tool_request_owner
module Store = Lane_addon_store
let get = function Ok value -> value | Error detail -> Alcotest.fail detail
let owned value = get (Result.map_error Owner.error_to_string value)
let some = function Some value -> value | None -> Alcotest.fail "missing retained work"
let json = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal
let replace key value = function
  | `Assoc fields -> `Assoc (List.map (fun (name, old) -> name, if name = key then value else old) fields)
  | _ -> Alcotest.fail "expected object"
let with_store f =
  let parent = Filename.temp_dir "curator-capture" "" in
  let rec remove path =
    match (Unix.lstat path).Unix.st_kind with
    | Unix.S_DIR -> Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path); Unix.rmdir path
    | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> Sys.remove path in
  Fun.protect ~finally:(fun () -> remove parent) (fun () ->
    let root = Filename.concat parent "store" in f root (Store.create ~root))
let retain ?(installation_id = "original-installation") ?(package_id = "curator")
    ?(tool = "classify") ~request_id ~request store =
  Owner.retain ~store ~scope:"workspace-curator" ~request_id ~installation_id ~package_id ~tool ~summary:`Null ~request
let load store request_id = Owner.load ~store ~scope:"workspace-curator" ~request_id
let test_original_destination_and_canonical_input_stay_immutable () = with_store (fun root store ->
  let request = `Assoc ["z", `List [`String "all input"]; "a", `Int 1] in
  owned (retain ~request_id:"same" ~request store);
  let equivalent = `Assoc ["a", `Float 1.; "z", `List [`String "all input"]] in
  owned (retain ~request_id:"same" ~request:equivalent (Store.create ~root));
  let conflicts = [
    (fun () -> retain ~installation_id:"replacement" ~request_id:"same" ~request store);
    (fun () -> retain ~package_id:"replacement" ~request_id:"same" ~request store);
    (fun () -> retain ~tool:"different" ~request_id:"same" ~request store);
    (fun () -> retain ~request_id:"same" ~request:(`Assoc ["changed",`Bool true]) store)] in
  (* Each attempted replacement must leave the original A binding intact. *)
  List.iter (fun change ->
    match change () with
    | Error Owner.Binding_conflict -> ()
    | Error (Owner.Store_unavailable _ | Owner.Invalid_identity _ | Owner.Invalid_request _) | Ok () ->
      Alcotest.fail "original destination or input changed") conflicts;
  owned (retain ~request_id:"same" ~request store);
  let restored = some (owned (load (Store.create ~root) "same")) in
  Alcotest.(check string) "original installation survives A-B-A" "original-installation" restored.installation_id;
  Alcotest.check json "complete canonical input survives" (get (Lane_addon_action.canonical request)) restored.request)

let test_bad_records_and_failed_publication_never_become_absence () = with_store (fun root store ->
  Out_channel.with_open_bin root (fun oc -> output_string oc "storage is a file");
  let request = `Assoc ["evidence", `String "complete"] in
  (match retain ~request_id:"original" ~request store with
   | Error (Owner.Store_unavailable _) -> ()
   | Error (Owner.Binding_conflict | Owner.Invalid_identity _ | Owner.Invalid_request _) | Ok () ->
     Alcotest.fail "unavailable store accepted capture");
  Sys.remove root;
  owned (retain ~request_id:"original" ~request store);
  let original = some (get (Store.load_tool_request_owner store ~scope:"workspace-curator" ~request_id:"original")) in
  let malformed = [replace "request_digest" (`String "wrong") original;
    replace "request_digest" (`String (Agent_core_sha256.hex "a body never published")) original;
    (match original with `Assoc fields -> `Assoc (("request",request) :: fields)
     | _ -> Alcotest.fail "stored object");
    replace "scope" (`String "other-workspace") original;
    replace "request_id" (`String "other-request") original;
    replace "schema" (`String "unknown") original;
    (match original with `Assoc fields -> `Assoc (("tool",`String "duplicate") :: fields)
     | _ -> Alcotest.fail "stored object")] in
  List.iter (fun bad ->
    get (Store.save_tool_request_owner store ~scope:"workspace-curator" ~request_id:"original" bad);
    (match load (Store.create ~root) "original" with
     | Error (Owner.Store_unavailable _) -> ()
     | Error (Owner.Binding_conflict | Owner.Invalid_identity _ | Owner.Invalid_request _) | Ok _ ->
       Alcotest.fail "damaged original record became absent or valid");
    (match retain ~request_id:"original" ~request store with
     | Error (Owner.Store_unavailable _) -> ()
     | Error (Owner.Binding_conflict | Owner.Invalid_identity _ | Owner.Invalid_request _) | Ok () ->
       Alcotest.fail "damaged fence was replaced");
    Alcotest.check json "failed retain preserves damaged evidence" bad
      (some (get (Store.load_tool_request_owner store ~scope:"workspace-curator" ~request_id:"original")))) malformed;
  List.iter (fun request ->
    (match retain ~request_id:"invalid" ~request store with
     | Error (Owner.Invalid_request _) -> ()
     | Error (Owner.Binding_conflict | Owner.Store_unavailable _ | Owner.Invalid_identity _) | Ok () ->
       Alcotest.fail "invalid JSON captured");
    Alcotest.(check bool) "invalid JSON did not publish a fence" true (owned (load store "invalid") = None))
    [`Assoc ["same",`Int 1; "same",`Int 2]; `Float Float.nan])

let () = Alcotest.run "Workspace Curator retained requests" ["capture", [
  Alcotest.test_case "original destination and canonical input" `Quick test_original_destination_and_canonical_input_stay_immutable;
  Alcotest.test_case "damaged fence and publication failure" `Quick test_bad_records_and_failed_publication_never_become_absence]]
