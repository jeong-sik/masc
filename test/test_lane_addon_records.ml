(** Record grants (RFC operator-quiz §4.5, K3): only an operator-owned
    declaration holds them, and each one is checked whole. *)
open Alcotest
module Records = Masc.Lane_addon_records
module Store = Masc.Lane_addon_store
module Reports = Masc.Published_artifact_store
module Request = Addon_records.Request
module Material = Addon_records.Material
module Pin = Addon_records.Pin

let binding records = `Assoc [ "sources", `List []; "records", `List records ]
let board ?(visibilities = [ "public"; "unlisted" ]) id =
  `Assoc [ "source_id", `String id; "kind", `String "board"; "visibilities", `List (List.map (fun v -> `String v) visibilities) ]
let repository ?(paths = [ "changelog.d/" ]) id =
  `Assoc [ "source_id", `String id; "kind", `String "repository"; "repository_id", `String "masc"
         ; "paths", `List (List.map (fun p -> `String p) paths) ]

let test_an_operator_declaration_holds_its_grants () =
  match Records.grants ~operator_owned:true (binding [ board "board"; repository "masc-repo" ]) with
  | Ok [ Records.Board { visibilities; _ }; Records.Repository { repository_id; paths; _ } ] ->
    check int "two visibilities" 2 (List.length visibilities);
    check string "the repository" "masc" repository_id;
    check (list string) "its paths" [ "changelog.d/" ] paths
  | Ok _ -> fail "two grants in order expected"
  | Error detail -> fail detail

let test_no_records_key_is_no_grant () =
  check bool "an ordinary binding" true (Records.grants ~operator_owned:false (`Assoc [ "sources", `List [] ]) = Ok [])

let test_only_an_operator_declaration_may_hold_grants () =
  check bool "a manual or Keeper-owned installation is refused" true
    (Result.is_error (Records.grants ~operator_owned:false (binding [ board "board" ])))

let test_each_grant_is_checked_whole () =
  List.iter (fun (label, records) ->
      check bool label true (Result.is_error (Records.grants ~operator_owned:true (binding records))))
    [ "a board grant without visibilities", [ `Assoc [ "source_id", `String "b"; "kind", `String "board" ] ]
    ; "an empty visibilities", [ board ~visibilities:[] "b" ]
    ; "an unknown visibility", [ board ~visibilities:[ "secret" ] "b" ]
    ; "an upper-case visibility", [ board ~visibilities:[ "Public" ] "b" ]
    ; "a kind this host does not have", [ `Assoc [ "source_id", `String "w"; "kind", `String "notepad" ] ]
    ; "the same source_id twice", [ board "x"; repository "x" ]
    ; "a path outside the repository", [ repository ~paths:[ "../secrets" ] "r" ]
    ; "an absolute path", [ repository ~paths:[ "/etc/passwd" ] "r" ]
    ; "an unknown key", [ `Assoc [ "source_id", `String "b"; "kind", `String "board"; "visibilities", `List [ `String "public" ]; "limit", `Int 3 ] ]
    ; "a blank source_id", [ board " " ] ]

let test_paths_cover_directories_and_files () =
  let paths = [ "changelog.d/"; "CHANGELOG.md" ] in
  check bool "a file in a granted directory" true (Records.covers ~paths "changelog.d/44216.md");
  check bool "a granted file" true (Records.covers ~paths "CHANGELOG.md");
  check bool "a file outside" false (Records.covers ~paths "lib/x.ml");
  check bool "a prefix that is not the directory" false (Records.covers ~paths "changelog.dx/a.md");
  check bool "a path that climbs out" false (Records.covers ~paths "changelog.d/../lib/x.ml")

let ok = function Ok value -> value | Error detail -> fail detail
let accepted result = ok (Result.map_error Addon_records.Errors.message result)
let published result = ok (Result.map_error Reports.error_message result)
let source_id = "study"
let world kind fields : Yojson.Safe.t = `Assoc (["source_id", `String source_id; "kind", `String kind] @ fields)
let reports names = world "artifacts" ["visibilities", `List (List.map (fun v -> `String v) names)]
let shared = reports ["shared"]
let private_reports = reports ["private"]
let tasks = world "tasks" []
let goals = world "goals" []

let world_permissions () =
  List.iter (fun grant ->
    check bool "unknown audience or field" true
      (Result.is_error (Records.grants ~operator_owned:true (binding [grant]))))
    [ world "artifacts" []; reports []; reports ["shared"; "shared"]; reports ["direct"];
      world "tasks" ["paths", `List []]; world "goals" ["visibilities", `List [`String "private"]] ];
  List.iter (fun grant ->
    check bool "operator declaration required" true
      (Result.is_error (Records.grants ~operator_owned:false (binding [grant]))))
    [ shared; private_reports; reports ["private"; "shared"]; tasks; goals ]

let workspace test () =
  Eio_main.run @@ fun env ->
  Masc_test_deps.init_eio_clock env;
  Masc_test_deps.with_scratch_workspace ~fs:(Eio.Stdenv.fs env) @@ fun config ->
  ignore (Masc.Workspace.init config ~agent_name:None);
  test config

let read ?(max_bytes = max_int) config grant start =
  let grants = ok (Records.grants ~operator_owned:true (binding [grant])) in
  Records.read_records ~config ~store:(Store.of_config config) ~grants ~source_id ~start
    ~github:(fun ~repository_id:_ -> fail "unexpected GitHub call")
    ~measure:(fun json -> String.length (Yojson.Safe.to_string json)) ~max_bytes

(* Hand a real host page to the worker parser. The reference in the
   worker's citation must resolve to the same records after reopening. *)
let page ?max_bytes config grant start =
  let value = match read ?max_bytes config grant start with
    | Records.Page json -> json
    | Not_allowed reason | Unavailable reason -> fail reason in
  let position = match start with
    | Records.From_beginning -> Request.After None
    | After cursor -> Request.After (Some cursor)
    | Since time -> Request.Since time in
  let request = Request.Read_records { request_id = "read"; source_id; position } in
  let grants = accepted (Addon_records.Grant.of_binding ["records", `List [grant]]) in
  match accepted (Addon_records.Read_result.parse request value grants) with
  | Answer (Page { next_cursor = Some cursor; complete; sha256; _ }), material ->
    let bytes = Yojson.Safe.to_string (Yojson.Safe.Util.member "records" value) in
    let reference = Store.blob_reference bytes in
    check (option string) "page address" (Some sha256) reference.sha256;
    check string "retained bytes" bytes (ok (Store.read_blob (Store.of_config config) reference));
    List.iter (fun (row : Material.t) ->
      check string "citation source" source_id row.source_id;
      check string "retained citation" sha256 row.sha256;
      check bool "material can be read from the log" true
        (row = accepted (Material.of_json (Material.to_json row)))) material;
    Records.After cursor, complete, material
  | _ -> fail "expected a page with a resume position"

let publish ?previous ~base_path content =
  let update = match previous with
    | None -> []
    | Some (id, revision) -> ["id", `String id; "expected_revision", `Int revision] in
  let request = ok (Masc.Published_artifact.request_of_json (`Assoc
    (update @ ["title", `String "Test report"; "summary", `String "Read published bytes";
               "format", `String "markdown"; "content", `String content]))) in
  published (Reports.publish ~base_path ~author:"writer" request)

let only = function [value] -> value | _ -> fail "expected one record"
let no_changes (_, complete, rows) = check bool "no other changes" true (complete && rows = [])

let artifact_revisions (config : Masc.Workspace.config) =
  let base_path = config.base_path in
  let report, first = publish ~base_path "first published body" in
  let id = report.id in
  ignore (publish ~base_path ~previous:(id, first.revision) "revised body");
  let ((initial, _, _) as hidden) = page config shared From_beginning in
  no_changes hidden;
  let _, _, private_rows = page config private_reports From_beginning in
  check (list string) "private grant" ["first published body"; "revised body"]
    (List.map (fun (row : Material.t) -> row.text) private_rows);
  ignore (published (Reports.set_shared ~base_path ~id ~shared:true));
  no_changes (page config private_reports From_beginning);
  let next, done_reading, rows = page ~max_bytes:1 config shared initial in
  check bool "another revision is pending" false done_reading;
  let first_read = only rows in
  check string "published version" (id ^ "@1") (Pin.to_text first_read.pin);
  check bool "first body is citable" true (Material.holds_quote first_read "first published body");
  check bool "later revision cannot justify the first" false (Material.holds_quote first_read "revised body");
  (match read config (reports ["private"; "shared"]) next with
   | Not_allowed _ -> ()
   | Page _ | Unavailable _ -> fail "the cursor was accepted under a different grant");
  let after, complete, rows = page config shared next in
  check bool "reached current edition" true complete;
  let second = only rows in
  check string "second edition" (id ^ "@2") (Pin.to_text second.pin);
  check bool "current body" true (Material.holds_quote second "revised body");
  no_changes (page config shared after);
  ignore (publish ~base_path ~previous:(id, 2) "third published body");
  let _, _, rows = page config shared after in
  check string "only the new revision" (id ^ "@3") (Pin.to_text (only rows).pin)

let publication_clock_rollback (config : Masc.Workspace.config) =
  let base_path = config.base_path in
  let report, first = publish ~base_path "inside the window" in
  let id = report.id in
  let report, second = publish ~base_path ~previous:(id, first.revision) "after clock rollback" in
  (* Keep the published bodies and revision order. Only the clock changes. *)
  let dated = { report with revisions =
    [ { second with created_at = "2026-01-01T09:00:00Z" };
      { first with created_at = "2026-01-01T10:00:00Z" } ] } in
  let dir = Filename.concat (Masc.Workspace.masc_dir config) "published_artifacts" in
  Fs_compat.save_file (Filename.concat dir (id ^ ".json"))
    (Yojson.Safe.to_string (Masc.Published_artifact.to_json dated));
  let since time = match Time_codec.parse_rfc3339 time with
    | Ok at -> Records.Since at | Error _ -> fail "window start" in
  no_changes (page config private_reports (since "2026-01-01T10:00:01Z"));
  let start = since "2026-01-01T09:30:00Z" in
  no_changes (page config shared start);
  let next, complete, rows = page ~max_bytes:1 config private_reports start in
  check bool "the newer revision is still pending" false complete;
  check string "the in-window publication was not skipped" (id ^ "@1") (Pin.to_text (only rows).pin);
  let after, complete, rows = page config private_reports next in
  check bool "read to the latest revision" true complete;
  check string "resume follows publication order" (id ^ "@2") (Pin.to_text (only rows).pin);
  no_changes (page config private_reports after)

let missing_publication (config : Masc.Workspace.config) =
  let base_path = config.base_path in
  let body = "retained publication" in
  let _, revision = publish ~base_path body in
  let at = match Time_codec.parse_rfc3339 revision.created_at with
    | Ok at -> at | Error _ -> fail "publication time" in
  no_changes (page config private_reports (Since (at +. 1.)));
  let start = Records.Since (at +. 0.5) in
  let store = Tool_blob_store.create ~base_path in
  (match Tool_blob_store.delete store ~sha256:revision.body.sha256 with
   | Ok true -> () | Ok false | Error _ -> fail "fixture blob was not removed");
  (match read config private_reports start with
   | Unavailable _ -> ()
   | Page _ | Not_allowed _ -> fail "an unavailable body was skipped");
  ignore (Tool_blob_store.put_durable store ~bytes:body ~mime:revision.body.mime);
  let _, _, rows = page config private_reports start in
  check bool "the same second belongs to the read window" true (Material.holds_quote (only rows) body)

let task_changes config =
  let description = "Keep the event before its effects" in
  let added = Masc_test_deps.add_task config ~title:"Ledger" ~priority:1 ~description in
  let current () = ok (Workspace_backlog.read_backlog_r config) in
  let update status =
    let backlog = current () in
    let task = only backlog.tasks in
    let updated = { task with task_status = status; created_at = "2026-01-01T00:00:00Z" } in
    Workspace_backlog.write_backlog config { backlog with tasks = [updated] } in
  update (Masc_domain.Claimed { assignee = "builder"; claimed_at = "2026-01-02T00:00:00Z" });
  let next, _, rows = page config tasks From_beginning in
  let claimed = only rows in
  (match claimed.pin with
   | Pin.Task { id; _ } -> check string "task id" added.task_id id
   | _ -> fail "missing task pin");
  check bool "description" true (Material.holds_quote claimed description);
  no_changes (page config tasks next);
  update Masc_domain.Todo;
  let after, _, rows = page config tasks next in
  check bool "release detected even with an earlier timestamp" true ((only rows).pin <> claimed.pin);
  no_changes (page config tasks after);
  update (Masc_domain.Done { assignee = "builder"; completed_at = "2026-01-03T00:00:00Z";
                            notes = Some "Confirmed against the event ledger" });
  let _, _, rows = page config tasks after in
  check bool "completion notes" true (Material.holds_quote (only rows) "Confirmed against the event ledger")

let goal_changes config =
  let id = "service@ready" in
  let write procedure =
    ignore (ok (Result.map_error Goal_store.write_error_to_string
      (Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "operator")
        ~id ~title:"Observe the service" ~measure:(Goal_measure_fixture.done_when "ready") ~procedure ()))) in
  write "read from the live endpoint";
  let next, _, rows = page config goals From_beginning in
  let original = only rows in
  (match original.pin with
   | Pin.Goal { id = captured; _ } -> check string "goal id" id captured
   | _ -> fail "missing goal pin");
  no_changes (page config goals next);
  write "measure delivery from the response";
  let after, _, rows = page config goals next in
  check bool "new criterion" true ((only rows).pin <> original.pin);
  check bool "current procedure" true (Material.holds_quote (only rows) "measure delivery from the response");
  no_changes (page config goals after)

let () =
  run "lane add-on record grants"
    [ ( "grants"
      , [ test_case "an operator declaration holds its grants" `Quick test_an_operator_declaration_holds_its_grants
        ; test_case "no records key is no grant" `Quick test_no_records_key_is_no_grant
        ; test_case "only an operator declaration may hold grants" `Quick test_only_an_operator_declaration_may_hold_grants
        ; test_case "each grant is checked whole" `Quick test_each_grant_is_checked_whole
        ; test_case "paths cover directories and files" `Quick test_paths_cover_directories_and_files
        ; test_case "world record permissions are explicit" `Quick world_permissions ] )
    ; ( "study"
      , [ test_case "publication visibility, paging and exact citations" `Quick (workspace artifact_revisions)
        ; test_case "a clock rollback cannot hide an earlier publication" `Quick (workspace publication_clock_rollback)
        ; test_case "an unreadable publication remains pending" `Quick (workspace missing_publication)
        ; test_case "a Task release restores its creation clock" `Quick (workspace task_changes)
        ; test_case "a changed Goal gets its own citation" `Quick (workspace goal_changes) ] ) ]
