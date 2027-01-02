module A = Masc.Published_artifact
module S = Masc.Published_artifact_store
module Tool_bridge = Masc.Tool_bridge
module Commit = Masc.Dashboard_observation_commit

let with_publication_changes f =
  let changes = ref [] in
  let unsubscribe = Commit.subscribe (function
    | Commit.Workspace { base_path; payload }
      when payload.topic = `Published_artifacts ->
        changes := (base_path, payload.scope) :: !changes
    | Commit.Workspace _ | Commit.Process _ -> ()) in
  Fun.protect ~finally:unsubscribe (fun () -> f changes)

let with_base f =
  let base = Filename.temp_file "published_artifact" "" in
  Sys.remove base;
  Unix.mkdir base 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () -> f base)

let store_ok = function
  | Ok value -> value
  | Error error -> Alcotest.fail (S.error_message error)

let request_json ?id ?expected_revision ?(title = "보고서") ?(format = "markdown") content =
  let update = match id, expected_revision with
    | None, None -> []
    | Some id, Some revision -> ["id", `String id; "expected_revision", `Int revision]
    | None, Some _ | Some _, None -> Alcotest.fail "test update is incomplete" in
  `Assoc (update @ ["title", `String title; "summary", `String "작업 결과";
                   "format", `String format; "content", `String content;
                   "task_id", `String "task-123"; "goal_id", `String "goal-456"])

let request ?id ?expected_revision ?title ?format content =
  match A.request_of_json (request_json ?id ?expected_revision ?title ?format content) with
  | Ok request -> request
  | Error message -> Alcotest.fail message

let publish ~base_path request = S.publish ~base_path ~author:"keeper-연구" request |> store_ok
let masc_dir base = Common.masc_dir_from_base_path ~base_path:base
let catalog_dir base = Filename.concat (masc_dir base) "published_artifacts"
let metadata_path base id = Filename.concat (catalog_dir base) (id ^ ".json")

let check_unavailable = function
  | Error (S.Unavailable _) -> ()
  | Error ((S.Invalid _ | S.Missing | S.Conflict _ | S.Commit_uncertain _) as error) ->
    Alcotest.failf "expected unavailable, received %s" (S.error_message error)
  | Ok _ -> Alcotest.fail "unsafe storage was accepted"

let share_ok = function
  | Ok value -> value
  | Error error -> Alcotest.fail (S.share_error_message error)

let share_request (artifact : A.t) suffix expected_version requested : Masc.Published_artifact_share.request =
  let latest = match artifact.revisions with latest :: _ -> latest | [] -> Alcotest.fail "artifact has no revisions" in
  { operation_id = "01890e2a-4c8e-7b21-9f3c-" ^ suffix; expected_version; requested;
    expected_artifact_revision = latest.revision;
    expected_artifact_sha256 = Agent_core_sha256.to_hex latest.body.sha256 }

let test_share_transactions () = with_base (fun base_path ->
  let module Share = Masc.Published_artifact_share in
  let artifact, _ = publish ~base_path (request "share concurrency") in
  let id = artifact.id in
  let left = share_request artifact "000000000011" 0 true in
  let right = share_request artifact "000000000012" 0 true in
  let save path request = Eio_unix.run_in_systhread (fun () -> S.change_share ~base_path:path ~id request) in
  let alias = Filename.concat base_path "." in
  let left_receipt, right_receipt = Eio.Fiber.pair (fun () -> save base_path left) (fun () -> save alias right) in
  let left_receipt = share_ok left_receipt and right_receipt = share_ok right_receipt in
  (match left_receipt.outcome, right_receipt.outcome with
   | Share.Applied { version = 1; shared = true }, Share.Conflict { version = 1; shared = true }
   | Share.Conflict { version = 1; shared = true }, Share.Applied { version = 1; shared = true } -> ()
   | (Share.Applied _ | Share.Conflict _), (Share.Applied _ | Share.Conflict _) ->
     Alcotest.fail "concurrent changes did not produce one winner and one conflict");
  Alcotest.(check bool) "legacy writer remains compatible" false
    (S.set_shared ~base_path ~id ~shared:false |> store_ok);
  let current = S.read_share ~base_path ~id |> share_ok in
  Alcotest.(check int) "legacy write advances the shared version" 2 current.version;
  Alcotest.(check bool) "later revocation is current" false current.shared;
  List.iter (fun (request, expected) ->
    let observed = S.find_share_receipt ~base_path ~id ~operation_id:request.Share.operation_id |> share_ok in
    Alcotest.(check bool) "receipt survives another writer" true (observed = Some expected);
    let replayed = S.change_share ~base_path ~id request |> share_ok in
    Alcotest.(check bool) "replay returns the original result" true (replayed = expected))
    [left, left_receipt; right, right_receipt];
  let after_replay = S.read_share ~base_path ~id |> share_ok in
  Alcotest.(check bool) "replay cannot undo the later revocation" true (after_replay = current))

let test_shared_read_pins_revision () = with_base (fun base_path ->
  let artifact, _ = publish ~base_path (request "previously public body") in
  let id = artifact.id in
  let guessed = "artifact-" ^ String.make 32 'f' in
  (match S.read_with_share ~base_path ~id:guessed ~revision:None ~allow_private:false with
   | Error (`Share S.Share_missing) -> ()
   | Ok (`Private | `Allowed _)
   | Error (`Share (S.Share_invalid _ | S.Share_operation_reused | S.Share_unavailable _ | S.Share_commit_uncertain _))
   | Error (`Artifact _) -> Alcotest.fail "missing artifact read was not refused");
  Alcotest.(check bool) "unknown read did not create a lock file" false
    (Sys.file_exists (Filename.concat (catalog_dir base_path) (guessed ^ ".lock")));
  (match S.read_with_share ~base_path:(Filename.concat base_path "missing-root") ~id:guessed ~revision:None ~allow_private:false with
   | Error (`Share (S.Share_unavailable _)) -> ()
   | Ok (`Private | `Allowed _)
   | Error (`Share (S.Share_invalid _ | S.Share_missing | S.Share_operation_reused | S.Share_commit_uncertain _))
   | Error (`Artifact _) -> Alcotest.fail "missing workspace root was not unavailable");
  let read ~allow_private = S.read_with_share ~base_path ~id ~revision:None ~allow_private in
  (match read ~allow_private:false with
   | Ok `Private -> ()
   | Ok (`Allowed _) | Error _ -> Alcotest.fail "private artifact was anonymously readable");
  ignore (S.set_shared ~base_path ~id ~shared:true |> store_ok);
  let result = S.For_testing.read_with_share_after_select ~base_path ~id ~revision:None ~allow_private:false
      ~after_select:(fun () ->
        ignore (S.set_shared ~base_path ~id ~shared:false |> store_ok);
        ignore (publish ~base_path (request ~id ~expected_revision:1 "new private body"))) in
  (match result with
   | Ok (`Allowed (snapshot, _, selected, content)) ->
     Alcotest.(check bool) "admission was shared" true snapshot.shared;
     Alcotest.(check int) "read retained the admitted revision" 1 selected.revision;
     Alcotest.(check string) "read retained the admitted body" "previously public body" content
   | Ok `Private | Error _ -> Alcotest.fail "admitted read did not return the selected revision");
  (match read ~allow_private:false with
   | Ok `Private -> ()
   | Ok (`Allowed _) | Error _ -> Alcotest.fail "new private revision was anonymously readable");
  (match read ~allow_private:true with
   | Ok (`Allowed (_, _, selected, content)) ->
     Alcotest.(check int) "operator reads the new revision" 2 selected.revision;
     Alcotest.(check string) "operator reads the new body" "new private body" content
   | Ok `Private | Error _ -> Alcotest.fail "operator could not read the private revision"))

let test_share_uncertain_commit () = with_base (fun base_path -> with_publication_changes (fun changes ->
  let module Share = Masc.Published_artifact_share in
  let artifact, _ = publish ~base_path (request "share recovery") in
  let id = artifact.id in
  let share_file = Filename.concat (catalog_dir base_path) (id ^ ".share") in
  Yojson.Safe.to_file share_file (`Assoc ["id", `String id; "shared", `Bool true]);
  let original = S.read_share ~base_path ~id |> share_ok in
  Alcotest.(check bool) "legacy share stays enabled" true original.shared;
  Alcotest.(check int) "legacy share starts at version zero" 0 original.version;
  let request = share_request artifact "000000000013" 0 false in
  let before_stage stage = match stage with
    | Masc.Keeper_fs.Parent_directory_fsync_after_rename ->
      raise (Unix.Unix_error (Unix.EIO, "fsync", "injected"))
    | Directory_prepare | Payload_encode | Temp_file_create | Payload_write | Payload_fsync
    | Temp_file_close | Atomic_rename | Temp_directory_fsync_after_rename -> () in
  let before = List.length !changes in
  let uncertain = match S.For_testing.change_share_before_stage ~before_stage ~base_path ~id request with
    | Error (S.Share_commit_uncertain receipt) -> receipt
    | Error ((S.Share_invalid _ | S.Share_missing | S.Share_operation_reused | S.Share_unavailable _) as error) ->
      Alcotest.fail (S.share_error_message error)
    | Ok _ -> Alcotest.fail "post-rename failure was reported as certain" in
  Alcotest.(check bool) "uncertain visible share write invalidates observers" true (List.length !changes > before);
  let visible = S.find_share_receipt ~base_path ~id ~operation_id:request.operation_id |> share_ok in
  Alcotest.(check bool) "uncertain receipt can be observed" true (visible = Some uncertain);
  let settled = S.change_share ~base_path ~id request |> share_ok in
  Alcotest.(check bool) "same operation settles the original receipt" true (settled = uncertain);
  (match settled.outcome with
   | Share.Applied { version = 1; shared = false } -> ()
   | Share.Applied _ | Share.Conflict _ -> Alcotest.fail "unexpected recovered share receipt");
  let current = S.read_share ~base_path ~id |> share_ok in
  Alcotest.(check int) "replay does not advance the version" 1 current.version;
  Alcotest.(check bool) "recovered revocation remains current" false current.shared))

let test_share_archives_and_downgrade () = with_base (fun base_path ->
  let module Share = Masc.Published_artifact_share in
  let artifact, _ = publish ~base_path (request "share archive") in
  let id = artifact.id in
  let future = share_request artifact "000000000021" 1 true in
  let refused = S.change_share ~base_path ~id future |> share_ok in
  (match refused.outcome with
   | Share.Conflict { version = 0; shared = false } -> ()
   | Share.Conflict _ | Share.Applied _ -> Alcotest.fail "future request did not conflict");
  let noop = share_request artifact "000000000022" 0 false in
  ignore (S.change_share ~base_path ~id noop |> share_ok);
  let replayed = S.change_share ~base_path ~id future |> share_ok in
  Alcotest.(check bool) "archived conflict replays after its version becomes current" true (refused = replayed);
  Alcotest.(check bool) "replay does not enable sharing" false (S.read_share ~base_path ~id |> share_ok).shared;
  (match S.change_share ~base_path ~id { future with requested = false } with
   | Error S.Share_operation_reused -> ()
   | Error ((S.Share_invalid _ | S.Share_missing | S.Share_unavailable _ | S.Share_commit_uncertain _) as error) ->
     Alcotest.fail (S.share_error_message error)
   | Ok _ -> Alcotest.fail "archived identity accepted a different request");
  let share_file = Filename.concat (catalog_dir base_path) (id ^ ".share") in
  Yojson.Safe.to_file share_file (`Assoc ["id", `String id; "shared", `Bool false]);
  (match S.read_share ~base_path ~id with
   | Error (S.Share_unavailable _) -> ()
   | Error ((S.Share_invalid _ | S.Share_missing | S.Share_operation_reused | S.Share_commit_uncertain _) as error) ->
     Alcotest.fail (S.share_error_message error)
   | Ok _ -> Alcotest.fail "legacy overwrite reset guarded share history");
  (match S.change_share ~base_path ~id future with
   | Error (S.Share_unavailable _) -> ()
   | Error ((S.Share_invalid _ | S.Share_missing | S.Share_operation_reused | S.Share_commit_uncertain _) as error) ->
     Alcotest.fail (S.share_error_message error)
   | Ok _ -> Alcotest.fail "legacy overwrite allowed a previously rejected request"))

let test_share_interrupted_migration () = with_base (fun base_path ->
  let module Share = Masc.Published_artifact_share in
  let artifact, _ = publish ~base_path (request "share interrupted migration") in
  let id = artifact.id in
  let share_file = Filename.concat (catalog_dir base_path) (id ^ ".share") in
  Yojson.Safe.to_file share_file (`Assoc ["id", `String id; "shared", `Bool true]);
  let operation = share_request artifact "000000000023" 0 false in
  let before_stage = function
    | Masc.Keeper_fs.Payload_write -> raise (Unix.Unix_error (Unix.EIO, "write", "injected"))
    | Directory_prepare | Payload_encode | Temp_file_create | Payload_fsync | Temp_file_close
    | Atomic_rename | Parent_directory_fsync_after_rename | Temp_directory_fsync_after_rename -> () in
  let uncertain = match S.For_testing.change_share_before_stage ~before_stage ~base_path ~id operation with
    | Error (S.Share_commit_uncertain receipt) -> receipt
    | Error ((S.Share_invalid _ | S.Share_missing | S.Share_operation_reused | S.Share_unavailable _) as error) ->
      Alcotest.fail (S.share_error_message error)
    | Ok _ -> Alcotest.fail "interrupted migration was reported as certain" in
  let _, new_revision = publish ~base_path (request ~id ~expected_revision:1 "new publication") in
  Alcotest.(check int) "publication first settles pending sharing" 2 new_revision.revision;
  let observed = S.read_share ~base_path ~id |> share_ok in
  Alcotest.(check int) "publication settled the pending migration" 1 observed.version;
  Alcotest.(check bool) "settled migration revokes sharing" false observed.shared;
  let settled = S.change_share ~base_path ~id operation |> share_ok in
  Alcotest.(check bool) "retry settles the original operation" true (settled = uncertain);
  (match settled.outcome with
   | Share.Applied { version = 1; shared = false } -> ()
   | Share.Applied _ | Share.Conflict _ -> Alcotest.fail "wrong recovered migration");
  Alcotest.(check bool) "recovered snapshot is private" false (S.read_share ~base_path ~id |> share_ok).shared;
  let other, _ = publish ~base_path (request "changed migration baseline") in
  let other_operation = share_request other "000000000023" 0 false in
  let other_file = Filename.concat (catalog_dir base_path) (other.id ^ ".share") in
  Yojson.Safe.to_file other_file (`Assoc ["id", `String other.id; "shared", `Bool true]);
  (match S.For_testing.change_share_before_stage ~before_stage ~base_path ~id:other.id other_operation with
   | Error (S.Share_commit_uncertain _) -> ()
   | Error ((S.Share_invalid _ | S.Share_missing | S.Share_operation_reused | S.Share_unavailable _) as error) ->
     Alcotest.fail (S.share_error_message error)
   | Ok _ -> Alcotest.fail "injected migration unexpectedly completed");
  let channel = open_out_bin other_file in
  output_string channel (Printf.sprintf "{ \"id\": \"%s\", \"shared\": true }" other.id);
  close_out channel;
  (match S.publish ~base_path ~author:"writer" (request ~id:other.id ~expected_revision:1 "blocked publication") with
   | Error (S.Unavailable _) -> ()
   | Error ((S.Invalid _ | S.Missing | S.Conflict _ | S.Commit_uncertain _) as error) -> Alcotest.fail (S.error_message error)
   | Ok _ -> Alcotest.fail "publication crossed a changed migration baseline");
  (match S.read_share ~base_path ~id:other.id with
   | Error (S.Share_unavailable _) -> ()
   | Error ((S.Share_invalid _ | S.Share_missing | S.Share_operation_reused | S.Share_commit_uncertain _) as error) ->
     Alcotest.fail (S.share_error_message error)
   | Ok _ -> Alcotest.fail "changed migration baseline was silently overwritten"))

let test_share_publication_precondition () = with_base (fun base_path ->
  let module Share = Masc.Published_artifact_share in
  let artifact, _ = publish ~base_path (request "observed publication") in
  let operation = share_request artifact "000000000024" 0 true in
  ignore (publish ~base_path (request ~id:artifact.id ~expected_revision:1 "newer publication"));
  let receipt = S.change_share ~base_path ~id:artifact.id operation |> share_ok in
  (match receipt.outcome with
   | Share.Conflict { version = 0; shared = false } when not receipt.publication_matches -> ()
   | Share.Applied _ | Share.Conflict _ -> Alcotest.fail "stale publication was shared");
  ignore (publish ~base_path (request ~id:artifact.id ~expected_revision:2 "another publication"));
  Alcotest.(check bool) "publication conflict replays its original result" true
    (S.change_share ~base_path ~id:artifact.id operation |> share_ok = receipt);
  Alcotest.(check bool) "stale publication stays private" false
    (S.read_share ~base_path ~id:artifact.id |> share_ok).shared)

let test_share_http_preconditions () = with_base (fun base_path ->
  let module Routes = Server_routes_http_routes_published_artifacts in
  let artifact, _ = publish ~base_path (request "share HTTP preconditions") in
  let config = Masc.Workspace.default_config base_path in
  let workspace = `Assoc ["base_path", `String (Unix.realpath base_path);
    "masc_root", `String (Unix.realpath (masc_dir base_path))] in
  let operation = share_request artifact "000000000031" 0 true in
  let fields = ["id", `String artifact.id; "shared", `Bool true;
    "operation_id", `String operation.operation_id; "expected_version", `Int 0;
    "expected_artifact_revision", `Int operation.expected_artifact_revision;
    "expected_artifact_sha256", `String operation.expected_artifact_sha256] in
  let decode fields = Routes.decode_share_request ~config ~body:(Yojson.Safe.to_string (`Assoc fields)) in
  (match decode (("expected_workspace", workspace) :: fields) with
   | Ok (id, decoded) ->
     Alcotest.(check bool) "bound request is retained" true (String.equal id artifact.id && decoded = operation)
   | Error _ -> Alcotest.fail "valid share request was refused");
  let expect status fields = match decode fields with
    | Error (_, actual) -> Alcotest.(check int) "share precondition refusal" status (Httpun.Status.to_code actual)
    | Ok _ -> Alcotest.fail "invalid share request was accepted" in
  expect 400 fields;
  expect 400 (("expected_workspace", workspace) :: ("shared", `Bool false) :: fields);
  expect 400 (("expected_workspace", workspace) :: ("operation_id", `String "invalid") :: List.remove_assoc "operation_id" fields);
  expect 400 (("expected_workspace", workspace) :: ("expected_version", `Int (-1)) :: List.remove_assoc "expected_version" fields);
  expect 400 (("expected_workspace", workspace) :: ("expected_artifact_revision", `Int 0) :: List.remove_assoc "expected_artifact_revision" fields);
  expect 400 (("expected_workspace", workspace) :: ("expected_artifact_sha256", `String "invalid") :: List.remove_assoc "expected_artifact_sha256" fields);
  let wrong_workspace = `Assoc ["base_path", `String "/another/workspace"; "masc_root", `String "/another/workspace/.masc"] in
  expect 409 (("expected_workspace", wrong_workspace) :: fields))

let test_edit_http_workspace_preconditions () = with_base (fun base_path ->
  let module Publication = Server_routes_http_routes_published_artifacts in
  let artifact, _ = publish ~base_path (request "original") in
  let config = Masc.Workspace.default_config base_path in
  let workspace = `Assoc ["base_path", `String (Unix.realpath base_path);
    "masc_root", `String (Unix.realpath (masc_dir base_path))] in
  let wrong = `Assoc ["base_path", `String "/other"; "masc_root", `String "/other/.masc"] in
  let fields = match request_json ~id:artifact.id ~expected_revision:1 "new" with
    | `Assoc fields -> fields | _ -> Alcotest.fail "fixture" in
  let publication workspace = Publication.decode_publication_request ~config ~body:
    (Yojson.Safe.to_string (`Assoc (("expected_workspace", workspace) :: fields))) in
  let refusal = function
    | Error (json, status) ->
      Alcotest.(check int) "different workspace refused" 409 (Httpun.Status.to_code status);
      Alcotest.(check bool) "refusal is machine-readable" true
        (Yojson.Safe.Util.member "code" json = `String "workspace_precondition_failed")
    | Ok _ -> Alcotest.fail "different workspace was accepted" in
  (match publication workspace with Ok _ -> () | Error _ -> Alcotest.fail "bound publication refused");
  refusal (publication wrong))

let test_create_and_revise () = with_base (fun base_path ->
  let empty = S.list_latest ~base_path |> store_ok in
  Alcotest.(check int) "fresh catalog is empty" 0 (List.length empty.latest_revisions);
  let original = "\239\187\191# 관찰 보고서\r\n\r\n| 항목 | 결과 |\r\n|---|---|\r\n| 보존 | ✅ |\r\n" in
  let artifact, first = publish ~base_path (request original) in
  Alcotest.(check int) "first revision" 1 first.revision;
  (* Read from durable metadata and a newly created blob store; no publisher
     object or in-memory catalog is carried across this boundary. *)
  Masc.Keeper_fs.clear_dir_cache ();
  let recovered, _, content = S.read ~base_path ~id:artifact.id ~revision:None |> store_ok in
  Alcotest.(check string) "fresh reader preserves exact source bytes" original content;
  Alcotest.(check string) "identity recovered" artifact.id recovered.id;
  Alcotest.(check bool) "new artifact is private by default" false
    (S.is_shared ~base_path ~id:artifact.id |> store_ok);
  Alcotest.(check bool) "enabling external sharing persists" true
    (S.set_shared ~base_path ~id:artifact.id ~shared:true |> store_ok);
  Alcotest.(check bool) "share state recovered" true
    (S.is_shared ~base_path ~id:artifact.id |> store_ok);
  Alcotest.(check bool) "revoking external sharing persists" false
    (S.set_shared ~base_path ~id:artifact.id ~shared:false |> store_ok);
  Alcotest.(check bool) "revoked share state recovered" false
    (S.is_shared ~base_path ~id:artifact.id |> store_ok);
  let next = "<!doctype html><html><body><h1>두 번째 보고서</h1></body></html>\n" in
  let _, second = publish ~base_path
    (request ~id:artifact.id ~expected_revision:1 ~format:"html" next) in
  Alcotest.(check int) "second revision" 2 second.revision;
  (match S.publish ~base_path ~author:"keeper-연구"
     (request ~id:artifact.id ~expected_revision:1 "stale update") with
   | Error (S.Conflict { expected = 1; actual = 2 }) -> ()
   | Error ((S.Invalid _ | S.Missing | S.Conflict _ | S.Unavailable _ | S.Commit_uncertain _) as error) ->
     Alcotest.fail (S.error_message error)
   | Ok _ -> Alcotest.fail "stale revision overwrote current report");
  let _, _, latest = S.read ~base_path ~id:artifact.id ~revision:None |> store_ok in
  let _, _, prior = S.read ~base_path ~id:artifact.id ~revision:(Some 1) |> store_ok in
  Alcotest.(check string) "latest body" next latest;
  Alcotest.(check string) "first revision remains immutable" original prior;
  let listing = S.list_with_authors ~base_path |> store_ok in
  Alcotest.(check int) "one report with two revisions" 1 (List.length listing.artifacts);
  Alcotest.(check int) "healthy listing" 0 (List.length listing.diagnostics);
  (match listing.artifacts with
   | [ row ] ->
     let open Yojson.Safe.Util in
     let blob = row |> member "body" |> member "_blob" in
     Alcotest.(check string) "listing strips large blob preview" "" (blob |> member "preview" |> to_string);
     Alcotest.(check string) "listing retains blob sha256"
       (Agent_core_sha256.to_hex second.body.sha256) (blob |> member "sha256" |> to_string)
   | _ -> Alcotest.fail "expected exactly one artifact in listing");
  let report, swept =
    Tool_result_sweep.sweep_ok ~base_path ~scope:Server_tool_blob_scope.scope in
  Alcotest.(check int) "both revision blobs are roots" 2 report.live_digests;
  Alcotest.(check int) "no published body deleted" 0 swept.deleted;
  List.iter (fun (revision, expected) ->
    let _, _, actual = S.read ~base_path ~id:artifact.id ~revision:(Some revision) |> store_ok in
    Alcotest.(check string) "revision survives the sweep" expected actual)
    [1, original; 2, next])

let test_publication_link_updates () = with_base (fun base_path ->
  let parse fields =
    match A.request_of_json (`Assoc (fields @
      ["title", `String "linked"; "summary", `String "work links";
       "format", `String "markdown"; "content", `String "body"])) with
    | Ok request -> request
    | Error error -> Alcotest.fail error in
  let update id revision fields =
    parse (["id", `String id; "expected_revision", `Int revision] @ fields) in
  let assert_links description task goal (revision : A.revision) =
    Alcotest.(check (option string)) (description ^ " task") task revision.task_id;
    Alcotest.(check (option string)) (description ^ " goal") goal revision.goal_id in
  let omitted = parse [] and clear = parse ["task_id", `Null; "goal_id", `Null] in
  Alcotest.(check bool) "omitted is preserved by request parser" true
    (omitted.task_id = A.Unspecified && omitted.goal_id = A.Unspecified);
  Alcotest.(check bool) "null is preserved by request parser" true
    (clear.task_id = A.Clear && clear.goal_id = A.Clear);
  let _, created_omitted = publish ~base_path omitted in
  let _, created_clear = publish ~base_path clear in
  assert_links "omitted creation" None None created_omitted;
  assert_links "null creation" None None created_clear;
  let artifact, first = publish ~base_path
    (parse ["task_id", `String "task-1"; "goal_id", `String "goal-1"]) in
  assert_links "creation" (Some "task-1") (Some "goal-1") first;
  let _, second = publish ~base_path (update artifact.id 1 []) in
  assert_links "omitted revision" (Some "task-1") (Some "goal-1") second;
  let _, third = publish ~base_path
    (update artifact.id 2 ["task_id", `Null; "goal_id", `String "goal-2"]) in
  assert_links "clear task and set goal" None (Some "goal-2") third;
  let _, fourth = publish ~base_path
    (update artifact.id 3 ["task_id", `String "task-2"; "goal_id", `Null]) in
  assert_links "set task and clear goal" (Some "task-2") None fourth;
  let _, recovered_first, _ = S.read ~base_path ~id:artifact.id ~revision:(Some 1) |> store_ok in
  let _, recovered_third, _ = S.read ~base_path ~id:artifact.id ~revision:(Some 3) |> store_ok in
  assert_links "old revision remains immutable" (Some "task-1") (Some "goal-1") recovered_first;
  assert_links "cleared link remains absent" None (Some "goal-2") recovered_third;
  List.iter (fun value -> match A.request_of_json (`Assoc
      ["title", `String "linked"; "summary", `String "links";
       "format", `String "markdown"; "content", `String "body"; "task_id", value]) with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail "invalid link accepted")
    [`String " "; `Int 1; `String "invalid \255"])

let test_utf8_boundaries () = with_base (fun base_path ->
  List.iter (fun json -> match A.request_of_json json with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail "malformed UTF-8 request was accepted")
    [request_json "invalid \255"; request_json ~title:"invalid \192\128" "content"];
  (match S.publish ~base_path ~author:"keeper\255" (request "valid content") with
   | Error (S.Invalid _) -> ()
   | Error ((S.Missing | S.Conflict _ | S.Unavailable _ | S.Commit_uncertain _) as error) ->
     Alcotest.fail (S.error_message error)
   | Ok _ -> Alcotest.fail "malformed UTF-8 author was accepted");
  let artifact, revision = publish ~base_path (request "valid content") in
  let bad_body = Tool_blob_store.put_durable (Tool_blob_store.create ~base_path)
    ~bytes:"invalid \255" ~mime:"text/markdown" in
  let corrupt = { artifact with A.revisions = [{ revision with A.body = bad_body }] } in
  Fs_compat.save_file (metadata_path base_path artifact.id)
    (Yojson.Safe.to_string (A.to_json corrupt));
  check_unavailable (S.read ~base_path ~id:artifact.id ~revision:None);
  let corrupt_author = { artifact with A.revisions = [{ revision with A.author = "keeper\255" }] } in
  Fs_compat.save_file (metadata_path base_path artifact.id)
    (Yojson.Safe.to_string (A.to_json corrupt_author));
  check_unavailable (S.read ~base_path ~id:artifact.id ~revision:None);
  let listing = S.list_latest ~base_path |> store_ok in
  Alcotest.(check int) "corrupt metadata omitted" 0 (List.length listing.latest_revisions);
  Alcotest.(check int) "corruption remains visible" 1 (List.length listing.latest_diagnostics))

let test_unsafe_directory () = with_base (fun base_path ->
  ignore (publish ~base_path (request "owned report"));
  let dir = catalog_dir base_path in
  Unix.chmod dir 0o777;
  Fun.protect ~finally:(fun () -> Unix.chmod dir 0o700) (fun () ->
    check_unavailable (S.list_latest ~base_path);
    check_unavailable (S.publish ~base_path ~author:"keeper" (request "blocked")));
  let held = dir ^ "-held" in
  Unix.rename dir held;
  Unix.symlink held dir;
  Fun.protect ~finally:(fun () -> Unix.unlink dir; Unix.rename held dir) (fun () ->
    check_unavailable (S.list_latest ~base_path);
    check_unavailable (S.publish ~base_path ~author:"keeper" (request "blocked")));
  let missing_root = Filename.concat base_path "nonexistent-base" in
  check_unavailable (S.list_latest ~base_path:missing_root))

let test_metadata_symlink () = with_base (fun base_path ->
  let artifact, _ = publish ~base_path (request "owned report") in
  let path = metadata_path base_path artifact.id in
  let held = Filename.concat base_path "held.json" in
  Unix.rename path held;
  Unix.symlink held path;
  check_unavailable (S.read ~base_path ~id:artifact.id ~revision:None);
  let listing = S.list_latest ~base_path |> store_ok in
  Alcotest.(check int) "symlink metadata omitted" 0 (List.length listing.latest_revisions);
  Alcotest.(check int) "symlink remains visible as diagnostic" 1 (List.length listing.latest_diagnostics))

let json_member name = function
  | `Assoc fields ->
    (match List.assoc_opt name fields with
     | Some value -> value
     | None -> Alcotest.failf "missing JSON field %s" name)
  | _ -> Alcotest.failf "expected JSON object for field %s" name

let json_string = function
  | `String text -> text
  | _ -> Alcotest.fail "expected JSON string"

let check_json label expected actual =
  Alcotest.(check bool) label true (Yojson.Safe.equal expected actual)

let publication_data (result : Masc.Keeper_tool_execution.t) =
  (match result.disposition with
   | Tool_result.Completed () -> ()
   | Tool_result.Deferred () -> Alcotest.fail "publication was deferred"
   | Tool_result.Failed class_ ->
     Alcotest.failf "publication failed: %s" (Tool_result.tool_failure_class_to_string class_));
  match result.data with
  | Some json -> json
  | None -> Alcotest.fail "publication succeeded without typed data"

let test_keeper_publication () = with_base (fun base_path ->
  let content = "# Keeper 보고서\r\n\r\n정확한 원문 ✅\r\n" in
  let author = "keeper-authenticated-연구" in
  let result = Masc.Keeper_artifact_publish.handle ~public_base:None ~base_path ~author
    ~args:(request_json content) in
  let data = publication_data result in
  check_json "publication schema" (`String "masc.published_artifact.v1")
    (json_member "schema" data);
  let summary = json_member "artifact" data in
  let id = json_member "id" summary |> json_string in
  Alcotest.(check bool) "generated publication identity" true (A.valid_id id);
  check_json "producer-owned author" (`String author) (json_member "author" summary);
  check_json "first version" (`Int 1) (json_member "revision" summary);
  check_json "open link" (`String (A.url id)) (json_member "url" summary);
  check_json "immutable revision link" (`String (A.url ~revision:1 id))
    (json_member "revision_url" data);
  (match data with
   | `Assoc fields ->
     Alcotest.(check bool) "no public address, no public link" false
       (List.mem_assoc "public_url" fields || List.mem_assoc "public_revision_url" fields)
   | _ -> Alcotest.fail "publication data is not an object");
  let _, stored_revision, actual = S.read ~base_path ~id ~revision:None |> store_ok in
  Alcotest.(check string) "tool persisted exact body" content actual;
  Alcotest.(check string) "durable author identity" author stored_revision.author;
  (match result.retained_artifacts with
   | [body] -> Alcotest.(check bool) "execution retains persisted body" true
       (Agent_core_sha256.equal stored_revision.body.sha256 body.sha256)
   | [] | _ :: _ :: _ -> Alcotest.fail "tool did not retain exactly one body");
  let revised = Masc.Keeper_artifact_publish.handle
    ~public_base:(Some "https://masc.example.test") ~base_path ~author
    ~args:(request_json ~id ~expected_revision:1 "updated by Keeper") in
  let revised_data = publication_data revised in
  check_json "the latest page on the address people open"
    (`String ("https://masc.example.test/dashboard#/knowledge/artifacts/" ^ id))
    (json_member "public_url" revised_data);
  check_json "the published revision on the address people open"
    (`String ("https://masc.example.test/dashboard#/knowledge/artifacts/" ^ id ^ "?revision=2"))
    (json_member "public_revision_url" revised_data);
  let second = json_member "artifact" revised_data in
  check_json "revision identity" (`String id) (json_member "id" second);
  check_json "version advances" (`Int 2) (json_member "revision" second);
  let rejected = Masc.Keeper_artifact_publish.handle ~public_base:None ~base_path ~author
    ~args:(request_json ~id ~expected_revision:1 "stale Keeper content") in
  (match rejected.disposition with
   | Tool_result.Failed Tool_result.Workflow_rejection -> ()
   | Tool_result.Completed () | Tool_result.Deferred ()
   | Tool_result.Failed (Tool_result.Dependency_unavailable | Tool_result.Policy_rejection
                       | Tool_result.Runtime_failure | Tool_result.Operator_cancelled) ->
     Alcotest.fail "stale tool revision was not a Workflow_rejection");
  let _, latest, actual = S.read ~base_path ~id ~revision:None |> store_ok in
  Alcotest.(check int) "stale tool call created no revision" 2 latest.revision;
  Alcotest.(check string) "stale tool call preserved committed body" "updated by Keeper" actual;
  let spoofed_args = match request_json content with
    | `Assoc fields -> `Assoc (("author", `String "spoofed-author") :: fields)
    | _ -> assert false in
  let spoofed = Masc.Keeper_artifact_publish.handle ~public_base:None ~base_path ~author
    ~args:spoofed_args in
  match spoofed.disposition with
  | Tool_result.Failed Tool_result.Policy_rejection -> ()
  | Tool_result.Completed () | Tool_result.Deferred ()
  | Tool_result.Failed (Tool_result.Dependency_unavailable | Tool_result.Workflow_rejection
                      | Tool_result.Runtime_failure | Tool_result.Operator_cancelled) ->
    Alcotest.fail "caller-supplied author was not refused")

let test_a_stored_file_is_published () = with_base (fun base_path ->
  let stored ~mime bytes =
    let file = Tool_blob_store.put_durable (Tool_blob_store.create ~base_path) ~bytes ~mime in
    "artifact", `String (Agent_core_sha256.to_hex file.Tool_output.sha256) in
  let publish document = Masc.Keeper_artifact_publish.handle ~public_base:None ~base_path
    ~author:"keeper-designer"
    ~args:(`Assoc (["title", `String "느린빵"; "summary", `String "첫 화면"; "format", `String "html"]
                   @ document)) in
  let page = "<!doctype html><html lang=\"ko\"><body>사워도우 60개 ✅</body></html>" in
  let named = stored ~mime:"application/octet-stream" page in
  let id = publication_data (publish [named]) |> json_member "artifact" |> json_member "id" |> json_string in
  let _, revision, actual = S.read ~base_path ~id ~revision:None |> store_ok in
  Alcotest.(check string) "the stored bytes are the document" page actual;
  Alcotest.(check string) "the document has the type of its format" "text/html" revision.body.mime;
  let refused reason expected document =
    match (publish document).disposition with
    | Tool_result.Failed class_ ->
      Alcotest.(check string) reason (Tool_result.tool_failure_class_to_string expected)
        (Tool_result.tool_failure_class_to_string class_)
    | Tool_result.Completed () | Tool_result.Deferred () -> Alcotest.failf "%s was published" reason in
  refused "a text beside a file" Tool_result.Policy_rejection [named; "content", `String page];
  refused "a picture" Tool_result.Policy_rejection [stored ~mime:"image/png" "\x89PNG\r\n\x1a\n"];
  refused "a file of blank lines" Tool_result.Policy_rejection [stored ~mime:"text/html" "\n \n"];
  refused "a file that nobody stored" Tool_result.Workflow_rejection
    ["artifact", `String (String.make 64 'a')];
  let listing = S.list_latest ~base_path |> store_ok in
  Alcotest.(check int) "nothing else was published" 1 (List.length listing.latest_revisions))

let test_publication_discovery () =
  let module D = Masc.Keeper_tool_descriptor in
  let descriptor = match D.find_id "keeper.artifact.publish" with
    | Some descriptor -> descriptor
    | None -> Alcotest.fail "artifact publication descriptor is missing" in
  let canonical = Masc.Keeper_runtime_schemas_toml.artifact_publish in
  Alcotest.(check string) "canonical tool name" "keeper_artifact_publish" canonical.name;
  Alcotest.(check bool) "descriptor uses canonical registry" true
    (descriptor.input_schema_source = D.Canonical_registry);
  check_json "canonical schema preserved" canonical.input_schema descriptor.input_schema;
  Alcotest.(check (list string)) "schema is model-projectable" []
    (D.model_schema_errors descriptor);
  Alcotest.(check (list string)) "Keeper discovery exposes publish tool"
    [canonical.name] (D.keeper_model_names descriptor);
  let projected = D.model_visible_schemas () |> List.find_opt (fun (schema : Masc_domain.tool_schema) ->
    String.equal schema.name canonical.name) in
  (match projected with
   | Some schema -> check_json "model receives canonical schema"
       canonical.input_schema schema.input_schema
   | None -> Alcotest.fail "publication is absent from model-visible tools");
  let input = request_json "new report" in
  Alcotest.(check (option bool)) "publication is a mutation" (Some false)
    (D.readonly_static_hint descriptor);
  Alcotest.(check (option bool)) "real publication input is a mutation" (Some false)
    (D.readonly_for_input descriptor ~input);
  Alcotest.(check bool) "publication mutations execute serially" true
    (descriptor.execution = D.Ordinary D.Serial);
  Alcotest.(check bool) "publication dispatches to actual producer" true
    (descriptor.runtime_handler = D.Tool_artifact_publish);
  let discovery = `Assoc (D.discovery_fields descriptor) in
  check_json "discovery identifies capability" (`String "keeper.artifact.publish")
    (json_member "id" discovery);
  check_json "discovery reports mutation policy" (`Bool false)
    (json_member "policy" discovery |> json_member "readonly_hint")

let test_keeper_model_publication_receipt () = with_base (fun base_path ->
  let base_path = Unix.realpath base_path in
  Masc_test_deps.with_workspace base_path (fun () ->
    Config_dir_resolver.reset ();
    Fun.protect ~finally:Config_dir_resolver.reset (fun () ->
      ignore (Masc_test_deps.init_unified_tool_registry ());
      let author = "published-receipt" in
      let meta = match Masc_test_deps.meta_of_json_fixture
          (`Assoc ["name", `String author]) with
        | Ok meta -> meta | Error detail -> Alcotest.fail detail in
      let descriptor = match Masc.Keeper_tool_descriptor.find_id "keeper.artifact.publish" with
        | Some descriptor -> descriptor | None -> Alcotest.fail "publication descriptor missing" in
      let publication_recovery = Masc.Keeper_publication_recovery_availability.
          {provider=non_runtime_provider; keeper_name=author} in
      let handler = Masc.Keeper_tools_agent_core_handler.make_keeper_tool_handler ~principal:None
          ~release_post:(fun _ ~draft:_ -> Ok ())
          ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
          ~name:descriptor.internal_name ~descriptor ~model_name:"keeper_artifact_publish"
          ~input_schema:descriptor.input_schema ~config:(Masc.Workspace.default_config base_path)
          ~meta ~publication_recovery
          ~ctx_snapshot:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"publication receipt fixture")
          ~keeper_turn_id:(fun () -> None) () in
      List.iter (fun (format, content) ->
        let result = handler (request_json ~format content) in
        let output = match Tool_bridge.to_agent_core_typed_result ~base_path
            ~model_projection:descriptor.model_output_projection result with
          | Ok output -> output | Error error -> Alcotest.fail error.message in
        let envelope = Yojson.Safe.from_string output.content in
        let data = json_member "structured_content" envelope in
        let summary = json_member "artifact" data in
        let id = json_member "id" summary |> json_string in
        check_json "model sees the immutable open link" (`String (A.url ~revision:1 id))
          (json_member "revision_url" data);
        check_json "model sees the committed version" (`Int 1) (json_member "revision" summary);
        let reference, projection = match Tool_bridge.artifact_manifest_reference result with
          | Ok value -> value | Error detail -> Alcotest.fail detail in
        Alcotest.(check bool) "publication opts into inline receipt delivery" true
          (projection = Tool_output.Inline_with_reference);
        let manifest = match Tool_blob_store.fetch (Tool_blob_store.create ~base_path)
            ~sha256:reference.sha256 with
          | Ok (Some bytes) -> Yojson.Safe.from_string bytes
          | Ok None -> Alcotest.fail "receipt manifest is missing"
          | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error) in
        (match Tool_output.artifact_manifest_of_json manifest with
         | Tool_output.Decoded_artifact_manifest {structured_content; artifact_refs=[body]; _} ->
           check_json "manifest retains the exact publication receipt" data structured_content;
           Alcotest.(check string) "manifest roots the original body"
             (Agent_core_sha256.hex content) (Agent_core_sha256.to_hex body.sha256)
         | Tool_output.Decoded_artifact_manifest _ | Tool_output.Not_artifact_manifest
         | Tool_output.Invalid_artifact_manifest _ -> Alcotest.fail "invalid publication receipt manifest");
        let _, _, stored = S.read ~base_path ~id ~revision:(Some 1) |> store_ok in
        Alcotest.(check string) "model receipt points to the original content" content stored)
        ["markdown", "probe"; "html", "<!doctype html><html lang=\"ko\"><body>음악 보고서 ✅</body></html>";
         "html_with_scripts", "<!doctype html><html lang=\"ko\"><body><p id=\"n\">1</p><script>n.textContent = 2</script></body></html>"];
      let listing = S.list_latest ~base_path |> store_ok in
      Alcotest.(check int) "each successful call publishes once" 3 (List.length listing.latest_revisions))))

let test_publication_manifest_failure_recovery () = with_base (fun base_path ->
  let content = "<!doctype html><html><body>committed report</body></html>" in
  let persist_manifest ~base_path result =
    let id = Tool_result.data result |> json_member "artifact" |> json_member "id" |> json_string in
    let _, _, stored = S.read ~base_path ~id ~revision:(Some 1) |> store_ok in
    Alcotest.(check string) "fault occurs after the actual publication" content stored;
    Error {Tool_bridge.kind=Artifact_storage_failure; message="injected receipt storage failure"} in
  let result = Masc.Keeper_artifact_publish.For_testing.handle_with_manifest
      ~persist_manifest ~public_base:None ~base_path ~author:"published-recovery"
      ~args:(request_json ~format:"html" content) in
  Alcotest.(check bool) "manifest failure is a typed runtime failure" true
    (result.disposition = Tool_result.Failed Tool_result.Runtime_failure);
  Alcotest.(check bool) "producer proves that publication committed" true
    (result.failure_effect_disposition = Tool_result.Proven_post_effect);
  let data = match result.data with Some data -> data | None -> Alcotest.fail "recovery receipt missing" in
  let id = data |> json_member "artifact" |> json_member "id" |> json_string in
  let failed = Tool_result.make_err ~tool_name:"keeper_artifact_publish"
      ~start_time:(Tool_timing.start ()) ~class_:Tool_result.Runtime_failure
      ~effect_disposition:result.failure_effect_disposition ~data result.raw_output in
  (match Tool_bridge.to_agent_core_typed_result ~base_path failed with
   | Ok _ -> Alcotest.fail "receipt failure was projected as success"
   | Error error ->
     Alcotest.(check bool) "publication must not be retried automatically" false error.recoverable;
     let recovery = Yojson.Safe.from_string error.message |> json_member "data" in
     check_json "model can recover the committed publication" data recovery;
     check_json "model sees the immutable recovery link" (`String (A.url ~revision:1 id))
       (json_member "revision_url" recovery));
  let listing = S.list_latest ~base_path |> store_ok in
  Alcotest.(check int) "a failed receipt leaves exactly one publication" 1 (List.length listing.latest_revisions);
  let _, revision, stored = S.read ~base_path ~id ~revision:(Some 1) |> store_ok in
  Alcotest.(check string) "publication body survives receipt failure" content stored;
  Alcotest.(check bool) "failure retains the committed body reference" true
    (result.retained_artifacts = [revision.body]))

let test_http_publication_errors () =
  let module Routes = Server_routes_http_routes_published_artifacts in
  let check_error expected_status expected_code error =
    let json, status = Routes.error_response error in
    Alcotest.(check int) "HTTP status" expected_status (Httpun.Status.to_code status);
    check_json "machine-readable error code" (`String expected_code) (json_member "code" json);
    json in
  ignore (check_error 404 "artifact_not_found" S.Missing);
  let conflict = check_error 409 "artifact_revision_conflict"
    (S.Conflict { expected = 1; actual = 2 }) in
  check_json "conflict identifies caller version" (`Int 1)
    (json_member "expected_revision" conflict);
  check_json "conflict identifies durable version" (`Int 2)
    (json_member "current_revision" conflict);
  let id = "artifact-" ^ String.make 32 'a' in
  let uncertain = check_error 503 "artifact_commit_uncertain"
    (S.Commit_uncertain { id; revision = 3; message = "parent directory sync failed" }) in
  check_json "uncertain create remains discoverable" (`String id) (json_member "id" uncertain);
  check_json "uncertain version can be reread" (`Int 3) (json_member "revision" uncertain);
  check_json "uncertain response links the exact revision" (`String (A.url ~revision:3 id))
    (json_member "url" uncertain);
  Alcotest.(check bool) "uncertain response explains reread before retry" true
    (String.trim (json_member "recovery" uncertain |> json_string) <> "")

(* Exercise the registered routes through Httpun so permission wrappers and
   anonymous sharing are tested together. *)
let test_workspace_http_permissions () = with_base (fun base_path ->
  Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
    let module Http = Masc.Http_server_eio in
    let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
    let player = Masc_test_rbac_fixture.player_credential_headers fx.player_credential in
    let service = Masc_test_rbac_fixture.service_headers fx.service_credential in
    let admin_get = Masc_test_rbac_fixture.admin_headers fx in
    let admin_post =
      Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
    in
    let invalid = [ "authorization", "Bearer invalid" ] in
    let markdown_source =
      "# Workspace shared document\n\nOption<String>\n\n"
      ^ "<details>\nA & B\n</details>\n\n"
      ^ "[unsafe link](javascript:void%280%29)\n"
    in
    let artifact, _ = publish ~base_path (request markdown_source) in
    let state = Masc.Mcp_server.For_testing.create_state ~base_path in
    let router = Http.Router.create ()
      |> Server_routes_http_routes_published_artifacts.add_routes in
    let authority = match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
      | Ok authority -> authority | Error `Malformed -> Alcotest.fail "invalid test request authority" in
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    let previous_startup = Masc.Server_startup_state.snapshot () in
    Server_auth.publish_server_state state;
    Fun.protect ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state previous_state;
      Masc.Server_startup_state.For_testing.restore previous_startup) (fun () ->
      Masc.Server_startup_state.mark_state_ready ();
      Server_request_authority.with_current authority (fun () ->
        let publication_request = request in
        let request ?(meth = "GET") ?(body = "") headers path =
          let output = Buffer.create 2048 in
          let connection = Httpun.Server_connection.create (fun reqd ->
            let request = Httpun.Reqd.request reqd in
            let reqd = Masc.Http_reqd.of_httpun reqd in
            Server_workspace_precondition.guard ~path:(Http.Request.path request) request reqd
              ~admitted:(fun () -> Http.Router.dispatch router request reqd)) in
          let extra_headers =
            List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers
            |> String.concat ""
          in
          let wire = Printf.sprintf "%s %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n%sContent-Length: %d\r\n\r\n%s"
            meth path extra_headers (String.length body) body in
          let input = Bigstringaf.of_string ~off:0 ~len:(String.length wire) wire in
          ignore (Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input));
          let rec drain () = match Httpun.Server_connection.next_write_operation connection with
            | `Write iovecs ->
              let n = List.fold_left (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
                Buffer.add_string output (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
                total + iov.len) 0 iovecs in
              Httpun.Server_connection.report_write_result connection (`Ok n); drain ()
            | `Yield when Buffer.length output = 0 ->
              let ready, resolve = Eio.Promise.create () in
              Httpun.Server_connection.yield_writer connection (fun () -> Eio.Promise.resolve resolve ());
              Eio.Promise.await ready; drain ()
            | `Yield | `Close _ -> () in
          drain ();
          let response = Buffer.contents output in
          match String.split_on_char ' ' response with
          | _ :: status :: _ -> int_of_string status, response
          | _ -> Alcotest.failf "invalid HTTP response: %S" response in
        let status ?meth ?body headers path = fst (request ?meth ?body headers path) in
        let check label expected actual = Alcotest.(check int) label expected actual in
        let doc = "/api/v1/published-artifacts/" ^ artifact.id in
        let view = "/shared/artifacts/" ^ artifact.id in
        check "private view is not anonymous" 401 (status [] view);
        check "private view requires sharing even for an admin" 401 (status admin_get view);
        let list = "/api/v1/published-artifacts" in
        check "Worker reads private workspace artifact" 200 (status worker doc);
        check "Service cannot read private workspace artifact" 403 (status service doc);
        let admin_status, admin_response = request admin_get doc in
        check "Admin reads workspace artifact" 200 admin_status;
        Alcotest.(check bool) "workspace artifact is not cached" true
          (String.lowercase_ascii admin_response |> String.split_on_char '\n'
           |> List.exists (fun line -> String.trim line = "cache-control: private, no-store"));
        check "private artifact is not anonymous" 401 (status [] doc);
        check "Player cannot read even an authenticated private document" 403 (status player doc);
        let post ?(body = "{}") headers path = status ~meth:"POST" ~body headers path in
        List.iter (fun path ->
          check "Admin can reach workspace write parser" 400 (post admin_post path);
          check "Worker cannot write workspace artifacts" 403 (post worker path);
          check "Player cannot write workspace artifacts" 403 (post player path);
          check "anonymous cannot write workspace artifacts" 401 (post [] path))
          [list];
        List.iter (fun path ->
          check "Worker cannot change admin-only artifact state" 403 (post worker path);
          check "Admin reaches admin-only write parser" 400 (post admin_post path))
          ["/api/v1/published-artifact-checks"; "/api/v1/published-artifact-shares"];
        let served = match Server_workspace_precondition.served_workspace () with
          | Some served -> served | None -> Alcotest.fail "test workspace not available" in
        let operation = share_request artifact "000000000099" 0 true in
        let share_body = Yojson.Safe.to_string (`Assoc ["id", `String artifact.id; "shared", `Bool true;
          "operation_id", `String operation.operation_id; "expected_version", `Int operation.expected_version;
          "expected_artifact_revision", `Int operation.expected_artifact_revision;
          "expected_artifact_sha256", `String operation.expected_artifact_sha256;
          "expected_workspace", `Assoc ["base_path", `String served.base_path; "masc_root", `String served.masc_root]]) in
        let legacy = Yojson.Safe.to_string (`Assoc ["id", `String artifact.id; "shared", `Bool true]) in
        check "unguarded sharing request is refused" 400 (post ~body:legacy admin_post "/api/v1/published-artifact-shares");
        let reader_base = "http://127.0.0.1:8935" in
        let apply_share label =
          let code, wire =
            Masc_test_deps.with_http_base_url (Some reader_base) @@ fun () ->
            request ~meth:"POST" ~body:share_body admin_post "/api/v1/published-artifact-shares"
          in
          check label 200 code;
          let separator = "\r\n\r\n" in
          match String_util.find_substring wire separator with
          | None -> Alcotest.fail "expected an HTTP response body"
          | Some index ->
              let pos = index + String.length separator in
              Yojson.Safe.from_string (String.sub wire pos (String.length wire - pos))
        in
        let enabled = apply_share "Admin enables external sharing" in
        Alcotest.(check string) "enabled share points to the reader"
          (reader_base ^ view)
          (Yojson.Safe.Util.(enabled |> member "current_share_url" |> to_string));
        check "same sharing operation can be reconciled" 200 (post ~body:share_body admin_post "/api/v1/published-artifact-shares");
        check "explicitly shared document is anonymously readable" 200 (status [] doc);
        let has text response = String_util.contains_substring response text in
        let view_status, markdown = request [] view in
        check "shared Markdown view is anonymous" 200 view_status;
        Alcotest.(check bool) "Markdown becomes a heading" true
          (has ">Workspace shared document</h1>" markdown);
        Alcotest.(check bool) "shared Markdown gets the themed foundation" true
          (has "<!doctype html><style data-masc-artifact-foundation=\"v1\">" markdown
           && has "prefers-color-scheme: dark" markdown);
        Alcotest.(check bool) "Markdown sits in one section of the reading column" true
          (has "<main class=\"masc-doc\"><article class=\"masc-section\">\n<h1" markdown
           && String.ends_with ~suffix:"</article></main>" markdown);
        Alcotest.(check bool) "the tab shows the artifact title" true
          (has "<title>보고서</title>" markdown);
        Alcotest.(check bool) "inline HTML remains visible as text" true
          (has "Option&lt;String&gt;" markdown);
        Alcotest.(check bool) "block HTML remains visible as text" true
          (has "&lt;details&gt;\nA &amp; B\n&lt;/details&gt;" markdown);
        Alcotest.(check bool) "unsafe link target is still suppressed" false
          (has "javascript:" markdown);
        let html = "<!doctype html><h1>Shared HTML</h1>" in
        ignore (publish ~base_path (publication_request ~id:artifact.id ~expected_revision:1 ~format:"html" html));
        let view_status, rendered = request [] view in
        check "shared HTML view is anonymous" 200 view_status;
        Alcotest.(check bool) "the foundation stylesheet follows the doctype" true
          (has "<!doctype html><style data-masc-artifact-foundation=\"v1\">" rendered);
        Alcotest.(check bool) "the stored body follows the stylesheet unchanged" true
          (String.ends_with ~suffix:"</style><h1>Shared HTML</h1>" rendered);
        let headers = String.lowercase_ascii rendered in
        List.iter (fun (label, text) -> Alcotest.(check bool) label true (has text headers))
          [ "HTML content type", "content-type: text/html"
          ; "opaque sandbox", "content-security-policy: sandbox;"
          ; "no network subresources by default", "default-src 'none'"
          ; "the fonts that the document carries", "font-src data:;"
          ; "no embedded documents", "frame-ancestors 'none'"
          ; "no sniffing", "x-content-type-options: nosniff"
          ; "no referrer", "referrer-policy: no-referrer"
          ; "no cache", "cache-control: no-store"
          ];
        let moving =
          "<!doctype html><p title=\"a\">움직임</p><script>const s = '</iframe>'; run()</script>" in
        ignore (publish ~base_path
          (publication_request ~id:artifact.id ~expected_revision:2 ~format:"html_with_scripts" moving));
        let view_status, rendered = request [] view in
        check "shared page with scripts is anonymous" 200 view_status;
        let body =
          match String_util.find_substring rendered "\r\n\r\n" with
          | Some index -> String.sub rendered (index + 4) (String.length rendered - index - 4)
          | None -> Alcotest.fail "expected an HTTP response body" in
        let elements name = Markup_document.(elements_named name (parse_html_text ~context:Document body)) in
        (match elements "iframe" with
         | [ frame ] ->
           Alcotest.(check (option string)) "it opens still" (Some "") (Markup_document.attribute "sandbox" frame);
           let page = Option.value ~default:"" (Markup_document.attribute "srcdoc" frame) in
           Alcotest.(check bool) "the frame holds the whole page" true
             (String.ends_with ~suffix:"run()</script>" page)
         | frames -> Alcotest.failf "expected one frame, got %d" (List.length frames));
        Alcotest.(check int) "the page's own script is not one of the document" 1
          (List.length (elements "script"));
        let headers = String.lowercase_ascii rendered in
        List.iter (fun (label, text) -> Alcotest.(check bool) label true (has text headers))
          [ "a document without an origin", "content-security-policy: sandbox allow-scripts;"
          ; "it may frame only the page frame", "frame-src http://127.0.0.1:8935/shared/page-frame;"
          ; "it is not framed itself", "frame-ancestors 'none'"
          ];
        let frame_status, frame = request [] "/shared/page-frame" in
        check "an anonymous reader gets the frame" 200 frame_status;
        let frame = String.lowercase_ascii frame in
        Alcotest.(check bool) "the frame connects to nothing" true
          (has "connection-allowlist: ()" frame && has "connect-src 'none'" frame);
        let charted =
          "<!doctype html><p title=\"a\">판매</p><script>const s = '</iframe>'; run()</script>"
          ^ "<figure data-masc-chart=\"column\"><table><tr><th>달</th><th>수</th></tr>"
          ^ "<tr><td>1월</td><td>10</td></tr></table></figure>" in
        ignore (publish ~base_path
          (publication_request ~id:artifact.id ~expected_revision:3 ~format:"html" charted));
        let assets = Filename.concat base_path "test-assets" in
        let dashboard = Filename.concat assets "dashboard" in
        Unix.mkdir assets 0o700;
        Unix.mkdir dashboard 0o700;
        Masc_test_deps.with_process_env "MASC_ASSETS_DIR" (Some assets) (fun () ->
          let view_status, rendered = request [] view in
          check "a chart page is shared without the drawing" 200 view_status;
          Alcotest.(check bool) "its tables are then shown as they are" true
            (has "content-security-policy: sandbox;" (String.lowercase_ascii rendered)
             && String.ends_with ~suffix:"</table></figure>" rendered);
          Fs_compat.save_file (Filename.concat dashboard "shared-charts.js") "var mascCharts = {}";
          let view_status, rendered = request [] view in
          check "a shared chart page is anonymous" 200 view_status;
          let headers, body =
            match String_util.find_substring rendered "\r\n\r\n" with
            | Some index ->
              ( String.lowercase_ascii (String.sub rendered 0 index)
              , String.sub rendered (index + 4) (String.length rendered - index - 4) )
            | None -> Alcotest.fail "expected an HTTP response body" in
          let elements name = Markup_document.(elements_named name (parse_html_text ~context:Document body)) in
          let page =
            match elements "iframe" with
            | [ frame ] ->
              Alcotest.(check (option string)) "the page waits in a frame without scripts" (Some "")
                (Markup_document.attribute "sandbox" frame);
              Option.value ~default:"" (Markup_document.attribute "srcdoc" frame)
            | frames -> Alcotest.failf "expected one frame, got %d" (List.length frames) in
          Alcotest.(check bool) "with the foundation and all of its text" true
            (has "<style data-masc-artifact-foundation=\"v1\">" page
             && String.ends_with ~suffix:"</table></figure>" page);
          (match elements "script" with
           | [ script ] ->
             let nonce = Option.value ~default:"" (Markup_document.attribute "nonce" script) in
             Alcotest.(check bool) "only the drawing is a script of the document" true
               (String.starts_with ~prefix:"var mascCharts = {}" (Markup_document.text_content script));
             Alcotest.(check bool) "and only its nonce may run" true
               (nonce <> ""
                && List.exists
                     (fun line ->
                       String.ends_with ~suffix:(Printf.sprintf "; script-src 'nonce-%s'" nonce)
                         (String.trim line))
                     (String.split_on_char '\n' headers))
           | scripts -> Alcotest.failf "expected one script, got %d" (List.length scripts));
          List.iter (fun (label, text) -> Alcotest.(check bool) label true (has text headers))
            [ "a document without an origin", "content-security-policy: sandbox allow-scripts; default-src 'none';"
            ; "it sends no form", "form-action 'none';"
            ; "its links keep their own base", "base-uri 'none';"
            ; "it is not framed itself", "frame-ancestors 'none'"
            ; "a page with a nonce is not stored", "cache-control: no-store"
            ];
          ignore (publish ~base_path
            (publication_request ~id:artifact.id ~expected_revision:4 ~format:"html" html));
          let view_status, rendered = request [] view in
          check "a page without charts is shared beside the drawing" 200 view_status;
          Alcotest.(check bool) "it takes the foundation" true
            (has "<style data-masc-artifact-foundation=\"v1\">" rendered);
          Alcotest.(check bool) "and is answered as it is, without scripts" true
            (has "content-security-policy: sandbox;" (String.lowercase_ascii rendered)
             && String.ends_with ~suffix:"</style><h1>Shared HTML</h1>" rendered));
        check "Player token does not bypass its permission even for a shared document" 403 (status player doc);
        check "Service token cannot read shared document as member" 403 (status service doc);
        check "invalid token does not become an anonymous shared read" 401 (status invalid doc);
        ignore (S.set_shared ~base_path ~id:artifact.id ~shared:false |> store_ok);
        check "revoked shared view returns 401" 401 (status [] view);
        let replay = apply_share "replay after revocation" in
        Alcotest.(check bool) "original receipt records the enable" true
          (Yojson.Safe.Util.(replay |> member "receipt" |> member "snapshot" |> member "shared" |> to_bool));
        Alcotest.(check bool) "the share is currently disabled" false
          (Yojson.Safe.Util.(replay |> member "current" |> member "shared" |> to_bool));
        Alcotest.(check bool) "the previous link is absent" true
          (List.assoc_opt "current_share_url" (Yojson.Safe.Util.to_assoc replay) = Some `Null);
        check "replay keeps the document private" 401 (status [] view);
        ignore (S.set_shared ~base_path ~id:artifact.id ~shared:true |> store_ok);
        Fs_compat.save_file (metadata_path base_path artifact.id) "{corrupt";
        let diagnostic = match S.read ~base_path ~id:artifact.id ~revision:None with
          | Error (S.Unavailable message) -> Yojson.Safe.to_string (`String message)
          | Error _ | Ok _ -> Alcotest.fail "expected an unavailable metadata fixture" in
        let anonymous_status, anonymous_body = request [] doc in
        let admin_status, admin_body = request admin_get doc in
        check "anonymous shared read reports storage failure" 503 anonymous_status;
        check "admin shared read reports storage failure" 503 admin_status;
        Alcotest.(check bool) "anonymous reader receives the public message" true
          (String_util.contains_substring anonymous_body "artifact store unavailable");
        Alcotest.(check bool) "anonymous reader receives no storage diagnostic" false
          (String_util.contains_substring anonymous_body diagnostic);
        Alcotest.(check bool) "authorized admin receives the diagnostic" true
          (String_util.contains_substring admin_body diagnostic)))))

let test_publication_and_sharing_notify () = with_base (fun base_path ->
  with_publication_changes (fun changes ->
    let remove_failed_subscriber = Commit.subscribe (fun _ -> failwith "injected observer failure") in
    let artifact, _ = Fun.protect ~finally:remove_failed_subscriber (fun () ->
      publish ~base_path (request "first observable publication")) in
    Alcotest.(check bool) "subscriber failure cannot erase publication result" true (!changes <> []);
    let before = List.length !changes in
    ignore (publish ~base_path (request ~id:artifact.id ~expected_revision:1 "second publication"));
    Alcotest.(check bool) "revising also notifies" true (List.length !changes > before);
    let listing = S.list_with_authors ~base_path |> store_ok in
    Alcotest.(check int) "a notified reader sees the committed inventory" 1 (List.length listing.artifacts);
    let _, latest, body = S.read ~base_path ~id:artifact.id ~revision:None |> store_ok in
    Alcotest.(check int) "reader sees the new revision" 2 latest.revision;
    Alcotest.(check string) "reader sees its exact source" "second publication" body;
    let before = List.length !changes in
    ignore (S.set_shared ~base_path ~id:artifact.id ~shared:true |> store_ok);
    Alcotest.(check bool) "sharing metadata is observable" true (List.length !changes > before);
    Alcotest.(check bool) "reader sees committed sharing" true (S.read_share ~base_path ~id:artifact.id |> share_ok).shared;
    Alcotest.(check bool) "notification retains the writer's workspace scope" true
      (List.for_all (fun (source, scope) -> String.equal source base_path && scope = `Workspace) !changes)))

let sample_png_bytes =
  "\137PNG\r\n\026\n\000\000\000\rIHDR\000\000\000\001\000\000\000\001\008\002\000\000\000\144wS\222"

let test_extract_media_refs_markdown_and_html () =
  let sha1 = String.make 64 '1' in
  let sha2 = String.make 64 '2' in
  let sha3 = String.make 64 '3' in
  let sha4 = String.make 64 '4' in
  let upper = String.make 64 'A' in
  let md =
    String.concat "\n"
      [ Printf.sprintf "![one](/api/v1/attachments/att_%s?max_px=640)" sha2
      ; Printf.sprintf "![[ media : att_%s | caption ]]" sha1
      ; Printf.sprintf "`![code](/api/v1/attachments/att_%s)`" sha3
      ; "```"
      ; Printf.sprintf "![[media:att_%s]]" sha3
      ; "```"
      ; Printf.sprintf "![ext](https://evil.example/api/v1/attachments/att_%s)" sha3
      ; Printf.sprintf "![long](/api/v1/attachments/att_%sdead)" sha3
      ; Printf.sprintf "![upper](/api/v1/media/%s)" upper
      ; Printf.sprintf "![dup](/api/v1/media/%s)" sha1
      ]
  in
  Alcotest.(check (list string)) "markdown media refs sorted and deduped"
    [ sha1; sha2 ]
    (List.map Agent_core_sha256.to_hex (A.extract_media_refs A.Markdown md));
  let html =
    Printf.sprintf
      "<!doctype html><html><head><style>.bg{background:url('/api/v1/attachments/att_%s?max_px=640')}</style>\
       <!-- <script> commented-out script tag with /api/v1/attachments/att_%s -->\
       <SCRIPT type=\"text/javascript\">const fake = \"/api/v1/media/%s\";</SCRIPT></head>\
       <body><img src=\"/api/v1/attachments/att_%s\"><img src='/api/v1/media/%s'>\
       <img src=/api/v1/media/%s><img src=\"https://other.example/api/v1/attachments/att_%s\">\
       <img src=\"/api/v1/attachments/att_%s0\"></body></html>"
      sha4 sha3 sha3 sha2 sha1 sha2 sha3 sha3
  in
  Alcotest.(check (list string)) "html media refs preserve style url(), skip comments/script, and survive commented script tags"
    [ sha1; sha2; sha4 ]
    (List.map Agent_core_sha256.to_hex (A.extract_media_refs A.Html html))

let test_exists_and_http_projection () = with_base (fun base_path ->
  let module Routes = Server_routes_http_routes_published_artifacts in
  let live_token, live_url =
    match Masc.Keeper_chat_media_store.persist_result
            ~base_dir:base_path ~media_type:"image/png" ~data:sample_png_bytes with
    | Ok (sha256, url) -> Agent_core_sha256.to_hex sha256, url
    | Error msg -> Alcotest.fail msg in
  let missing_token = String.make 64 'e' in
  let md = Printf.sprintf "# Report\n\n![live](%s)\n![[media:%s|missing]]\n" live_url missing_token in
  let pub_result = Masc.Keeper_artifact_publish.handle ~public_base:None ~base_path
    ~author:"keeper-media"
      ~args:(request_json md) in
  let pub_data = publication_data pub_result in
  let expected_refs = List.sort String.compare [ live_token; missing_token ] in
  check_json "keeper receipt exposes media_refs"
    (`List (List.map (fun s -> `String s) expected_refs))
    (json_member "media_refs" pub_data);
  check_json "keeper receipt warns on missing_media_refs"
    (`List [ `String missing_token ])
    (json_member "missing_media_refs" pub_data);
  (* The HTTP route answers from the same lookup as the keeper tool: the live
     image sits in the attachment store, so only the unknown digest is missing. *)
  let http_publication =
    Routes.publish ~config:(Masc.Workspace.default_config base_path) ~actor:"operator"
      ~body:(Yojson.Safe.to_string (request_json md)) in
  Alcotest.(check int) "HTTP publish creates the artifact" 201
    (Httpun.Status.to_code http_publication.Routes.status);
  check_json "HTTP publish exposes media_refs"
    (`List (List.map (fun s -> `String s) expected_refs))
    (json_member "media_refs" http_publication.Routes.json);
  check_json "HTTP publish warns only on the digest no store holds"
    (`List [ `String missing_token ])
    (json_member "missing_media_refs" http_publication.Routes.json);
  let id = pub_data |> json_member "artifact" |> json_member "id" |> json_string in
  Alcotest.(check bool) "exists Ok true for published artifact" true
    (S.exists ~base_path ~id |> store_ok);
  Alcotest.(check bool) "exists Ok false for missing artifact" false
    (S.exists ~base_path ~id:("artifact-" ^ String.make 32 '0') |> store_ok);
  Alcotest.(check bool) "exists Ok false for invalid id" false
    (S.exists ~base_path ~id:"bad" |> store_ok);
  let html_token = String.make 64 'c' in
  let html = Printf.sprintf "<!doctype html><html><body><img src=\"/api/v1/media/%s\"></body></html>" html_token in
  ignore (publish ~base_path (request ~id ~expected_revision:1 ~format:"html" html));
  let req = Httpun.Request.create `GET ("/api/v1/published-artifacts/" ^ id) in
  (match Routes.read ~host_detail:Routes.Shown ~base_path ~actor:(Some "admin") ~request:req with
   | Routes.Response { Routes.status = `OK; json } ->
     check_json "HTTP read exposes latest revision media_refs"
       (`List [ `String html_token ])
       (json_member "media_refs" json)
   | Routes.Private | Routes.Response _ -> Alcotest.fail "HTTP read of HTML artifact failed");
  (* Corrupt metadata must return Error Unavailable rather than Ok false. *)
  Fs_compat.save_file (metadata_path base_path id) "{corrupt";
  check_unavailable (S.exists ~base_path ~id))

let new_wiki_page ~title ~body : Masc.Wiki_page_save.request =
  { expected_sha256 = None; expected_revision = None; title = Some title
  ; summary = Some "wiki fixture"; source = Some Masc.Wiki_page.Observation
  ; tags = Some [ "media" ]; body; note = None }

let save_wiki_page ~config ~slug request =
  Masc.Wiki_page_save.save ~config ~actor:"tester" ~slug request

let wiki_refusal = function
  | Masc.Wiki_page_save.Saved _ -> "none"
  | Masc.Wiki_page_save.Conflict_cas Masc.Wiki_page_save.Other_page -> "another page is there"
  | Masc.Wiki_page_save.Conflict_cas Masc.Wiki_page_save.No_page -> "no page is there"
  | Masc.Wiki_page_save.Validation_failed message
  | Masc.Wiki_page_save.Unavailable message -> message

let test_wiki_page_embeds_media_refs_and_lint () = with_base (fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let live_token, live_url =
    match Masc.Keeper_chat_media_store.persist_result
            ~base_dir:base_path ~media_type:"image/png" ~data:sample_png_bytes with
    | Ok (sha256, url) -> Agent_core_sha256.to_hex sha256, url
    | Error msg -> Alcotest.fail msg in
  let missing_token = String.make 64 'd' in
  let raw_html_token = String.make 64 '7' in
  let artifact, _ = publish ~base_path (request "# Embedded Artifact") in
  let missing_artifact = "artifact-" ^ String.make 32 '9' in
  let save ~slug ~title ~body =
    match save_wiki_page ~config ~slug (new_wiki_page ~title ~body) with
    | Masc.Wiki_page_save.Saved saved -> saved
    | refused -> Alcotest.fail ("wiki save refused: " ^ wiki_refusal refused) in
  let (_ : Masc.Wiki_page_save.saved) = save ~slug:"target-note" ~title:"Target Note"
    ~body:"## Sources\n- repo:jeong-sik/masc:lib/wiki_link.ml\n" in
  let host_body =
    String.concat "\n"
      [ Printf.sprintf "![Live](%s)" live_url
      ; Printf.sprintf "![[media:%s|Missing Media]]" missing_token
      ; Printf.sprintf "<img src=\"/api/v1/media/%s\" alt=\"Raw HTML\" />" raw_html_token
      ; "![[wiki:target-note|Target]]"
      ; Printf.sprintf "![[artifact:%s|Live Artifact]]" artifact.id
      ; Printf.sprintf "![[artifact:%s|Missing Artifact]]" missing_artifact
      ; "![[media:bad-hex]]"
      ; "![[custom:foo]]"
      ; "## Sources"
      ; "- repo:jeong-sik/masc:lib/wiki_link.ml"
      ] in
  let saved = save ~slug:"host-note" ~title:"Host Note" ~body:host_body in
  let expected_media = List.sort String.compare [ live_token; missing_token; raw_html_token ] in
  Alcotest.(check (list bool)) "a save names the missing media, a raw HTML img included"
    [ true; true; false ]
    (List.map
       (fun token ->
          List.exists
            (fun warning -> String_util.contains_substring warning token)
            saved.Masc.Wiki_page_save.warnings)
       [ missing_token; raw_html_token; live_token ]);
  let read slug =
    match Masc.Wiki_detail_page.read ~base_path ~slug with
    | Ok page -> page
    | Error error -> Alcotest.fail (Masc.Wiki_detail_page.error_message error) in
  let host = read "host-note" in
  Alcotest.(check (list string)) "the page read gives sorted media_refs including raw HTML img"
    expected_media (List.map Agent_core_sha256.to_hex host.media_refs);
  Alcotest.(check (list string)) "each embed is read as what it names"
    [ "media"; "media"; "wiki"; "artifact"; "artifact"; "invalid media"; "unsupported custom" ]
    (List.map
       (fun (embed : Masc.Wiki_detail_page.embed_view) ->
          match embed.kind with
          | Embed_media _ -> "media"
          | Embed_wiki -> "wiki"
          | Embed_artifact -> "artifact"
          | Embed_invalid kind -> "invalid " ^ Masc.Wiki_link.embed_kind_to_string kind
          | Embed_unsupported scheme -> "unsupported " ^ scheme)
       host.embeds);
  Alcotest.(check (list string)) "wiki embed registers backlink"
    [ "host-note" ] (read "target-note").backlinks;
  let kinds = List.map Masc.Wiki_lint.kind_of_finding host.findings in
  List.iter
    (fun kind ->
       Alcotest.(check bool) (Masc.Wiki_lint.kind_to_string kind ^ " reported") true
         (List.mem kind kinds))
    [ Masc.Wiki_lint.Broken_media_embed_kind; Broken_artifact_embed_kind; Invalid_embed_kind
    ; Unsupported_embed_kind ])

(* Every list, search and read of the wiki leaves out a page over the limit.
   A save that would make one is refused, and the page stays as it was. *)
let test_a_wiki_save_over_the_page_limit_is_refused () = with_base (fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let save = save_wiki_page ~config ~slug:"long-note" in
  let first = new_wiki_page ~title:"Long note" ~body:"first body" in
  (match save first with
   | Masc.Wiki_page_save.Saved _ -> ()
   | refused -> Alcotest.fail ("wiki save refused: " ^ wiki_refusal refused));
  (match
     save { first with expected_revision = Some 1
          ; body = String.make Masc.Wiki_page.max_page_bytes 'x' }
   with
   | Masc.Wiki_page_save.Validation_failed _ -> ()
   | Masc.Wiki_page_save.Saved _ ->
     Alcotest.fail "a page that no reader opens was answered as saved"
   | (Masc.Wiki_page_save.Conflict_cas _ | Masc.Wiki_page_save.Unavailable _) as other ->
     Alcotest.fail ("not refused for its size: " ^ wiki_refusal other));
  match Masc.Wiki_detail_page.read ~base_path ~slug:"long-note" with
  | Ok page -> Alcotest.(check int) "the earlier revision is still served" 1 page.fm.revision
  | Error error -> Alcotest.fail (Masc.Wiki_detail_page.error_message error))

(* The dashboard resolves these addresses to the artifact detail route:
   dashboard/src/routes/router.test.ts spells the same strings. *)
let test_link_addresses_the_artifact_detail_route () =
  let id = "artifact-" ^ String.make 32 'a' in
  Alcotest.(check string) "open link"
    ("/dashboard#/knowledge/artifacts/" ^ id) (A.url id);
  Alcotest.(check string) "fixed revision link"
    ("/dashboard#/knowledge/artifacts/" ^ id ^ "?revision=3") (A.url ~revision:3 id);
  (* The address people open goes in front: a Keeper hands these to a person
     who is not on the server's computer. *)
  let public_base = "https://masc.example.test" in
  Alcotest.(check string) "public open link"
    ("https://masc.example.test/dashboard#/knowledge/artifacts/" ^ id)
    (A.public_url ~public_base id);
  Alcotest.(check string) "public fixed revision link"
    ("https://masc.example.test/dashboard#/knowledge/artifacts/" ^ id ^ "?revision=3")
    (A.public_url ~public_base ~revision:3 id);
  Alcotest.(check string) "share link"
    ("https://masc.example.test/shared/artifacts/" ^ id)
    (A.share_url ~public_base id)

let test_catalog_settled_cache_hit_and_tamper_invalidation () = with_base (fun base_path ->
  let artifact, _ = publish ~base_path (request "settled catalog report") in
  let dir = catalog_dir base_path in
  let file = metadata_path base_path artifact.id in
  Unix.sleepf 0.07;
  let catalog () = (S.list_latest ~base_path |> store_ok).latest_revisions in
  (* The cache keeps the decoded revisions, so a hit answers the same values. *)
  let same_revisions = List.equal (fun (_, a) (_, b) -> a == b) in
  let l1 = catalog () in
  Alcotest.(check bool) "settled clean catalog listing hits cache" true
    (same_revisions l1 (catalog ()));
  Alcotest.(check int) "one artifact listed" 1 (List.length l1);
  let latest_of () =
    List.assoc_opt artifact.id (catalog ())
  in
  Alcotest.(check (option int)) "list_latest reads the settled catalog" (Some 1)
    (Option.map (fun (r : A.revision) -> r.revision) (latest_of ()));
  let _, revised =
    publish ~base_path
      (request ~id:artifact.id ~expected_revision:1 "settled catalog report v2")
  in
  Alcotest.(check bool) "list_latest gives the revision a publish adds, as stored" true
    (latest_of () = Some revised);
  ignore (publish ~base_path (request "second catalog report"));
  Alcotest.(check int) "two artifacts listed after publish" 2 (List.length (catalog ()));
  Unix.sleepf 0.07;
  let l3 = catalog () in
  Alcotest.(check bool) "re-settled catalog caches again" true (same_revisions l3 (catalog ()));
  Unix.chmod dir 0o777;
  Fun.protect ~finally:(fun () -> Unix.chmod dir 0o700) (fun () ->
    check_unavailable (S.list_latest ~base_path));
  Unix.sleepf 0.07;
  let l5 = catalog () in
  Alcotest.(check bool) "catalog cache warms again after chmod recovery" true
    (same_revisions l5 (catalog ()));
  let held = Filename.concat base_path "held-settled-artifact.json" in
  Unix.rename file held;
  Fun.protect ~finally:(fun () -> Unix.unlink file; Unix.rename held file) (fun () ->
    Unix.symlink held file;
    let symlinked = S.list_latest ~base_path |> store_ok in
    Alcotest.(check int) "symlink replacement invalidates settled catalog cache" 1
      (List.length symlinked.latest_diagnostics)))

let () = Eio_main.run (fun _ ->
  Alcotest.run "published reports"
    ["durable catalog", [
      Alcotest.test_case "links address the artifact detail route" `Quick test_link_addresses_the_artifact_detail_route;
      Alcotest.test_case "create, reread, CAS revise and retain history" `Quick test_create_and_revise;
      Alcotest.test_case "omitted, cleared and replaced work links" `Quick test_publication_link_updates;
      Alcotest.test_case "reject malformed UTF-8 at publication and read" `Quick test_utf8_boundaries;
      Alcotest.test_case "unsafe directory is unavailable, not empty" `Quick test_unsafe_directory;
      Alcotest.test_case "metadata symlink is unavailable" `Quick test_metadata_symlink;
      Alcotest.test_case "settled catalog cache hits and invalidates on write or tamper" `Quick
        test_catalog_settled_cache_hit_and_tamper_invalidation;
      Alcotest.test_case "extract media refs from Markdown and HTML" `Quick test_extract_media_refs_markdown_and_html;
      Alcotest.test_case "Artifact exists error fidelity and HTTP/Keeper media refs projection" `Quick test_exists_and_http_projection;
      Alcotest.test_case "wiki page embeds, media_refs, backlinks and embed lint" `Quick test_wiki_page_embeds_media_refs_and_lint;
      Alcotest.test_case "a wiki save over the page limit is refused" `Quick
        test_a_wiki_save_over_the_page_limit_is_refused];
     "external sharing", [
      Alcotest.test_case "publication and sharing notify their readers" `Quick test_publication_and_sharing_notify;
      Alcotest.test_case "concurrent requests and later replay" `Quick test_share_transactions;
      Alcotest.test_case "anonymous read pins its admitted revision" `Quick test_shared_read_pins_revision;
      Alcotest.test_case "uncertain commit and legacy share recovery" `Quick test_share_uncertain_commit;
      Alcotest.test_case "archived conflicts and legacy overwrite" `Quick test_share_archives_and_downgrade;
      Alcotest.test_case "pre-rename migration failure recovers" `Quick test_share_interrupted_migration;
      Alcotest.test_case "publication revision is bound to share request" `Quick test_share_publication_precondition;
      Alcotest.test_case "HTTP workspace and share version preconditions" `Quick test_share_http_preconditions];
     "Keeper and HTTP publication", [
      Alcotest.test_case "HTTP edit body is bound to its workspace" `Quick test_edit_http_workspace_preconditions;
      Alcotest.test_case "producer persists exact content, identity and CAS" `Quick test_keeper_publication;
      Alcotest.test_case "a stored file is published by its sha256" `Quick test_a_stored_file_is_published;
      Alcotest.test_case "model-facing receipt preserves links and durable manifests" `Quick test_keeper_model_publication_receipt;
      Alcotest.test_case "manifest failure preserves committed publication recovery" `Quick test_publication_manifest_failure_recovery;
      Alcotest.test_case "publish discovery preserves schema and mutation policy" `Quick test_publication_discovery;
      Alcotest.test_case "HTTP errors carry status and recovery identity" `Quick test_http_publication_errors;
      Alcotest.test_case "workspace HTTP permissions" `Quick test_workspace_http_permissions]])
