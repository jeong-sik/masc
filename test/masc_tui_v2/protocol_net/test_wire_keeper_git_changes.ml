(* Strict wire decoding tests for Keeper git checkout-grouped changed files
   and Patchbay group check runs. *)

open Masc_tui_protocol

let parse raw = Yojson.Safe.from_string raw

let check_error label res =
  Alcotest.(check bool) label true (Result.is_error res)

let test_git_paths () =
  Alcotest.(check string) "checkouts path encodes keeper"
    "/api/v1/git/checkouts?keeper=alpha%2F1"
    (Wire_keeper_git_changes.checkouts_path ~keeper:" alpha/1 ");
  Alcotest.(check string) "changes path keeps empty root folder"
    "/api/v1/git/changes?keeper=alpha&path="
    (Wire_keeper_git_changes.changes_path ~keeper:"alpha" ~folder:"");
  Alcotest.(check string) "changes path encodes subpath"
    "/api/v1/git/changes?keeper=alpha&path=repos%2Fmy%20app"
    (Wire_keeper_git_changes.changes_path ~keeper:"alpha" ~folder:"repos/my app")

let test_work_folders_valid () =
  let raw =
    {|{
      "folders": [
        {"path": "", "state": "branch", "branch": "feat/tui"},
        {"path": "sub/wt", "state": "detached", "branch": null},
        {"path": "broken", "state": "unread", "branch": null}
      ],
      "complete": false
    }|}
  in
  match Wire_keeper_git_changes.decode_work_folders (parse raw) with
  | Error msg -> Alcotest.fail ("expected valid work_folders: " ^ msg)
  | Ok wf ->
      Alcotest.(check bool) "complete is false" false wf.complete;
      Alcotest.(check int) "three folders decoded" 3 (List.length wf.folders);
      (match wf.folders with
      | [ f0; f1; f2 ] ->
          Alcotest.(check string) "root folder path is empty" "" f0.path;
          Alcotest.(check bool) "branch head" true
            (Wire_keeper_git_changes.equal_work_folder_head f0.head
               (Branch "feat/tui"));
          Alcotest.(check string) "second folder path" "sub/wt" f1.path;
          Alcotest.(check bool) "detached head" true
            (Wire_keeper_git_changes.equal_work_folder_head f1.head Detached);
          Alcotest.(check string) "third folder path" "broken" f2.path;
          Alcotest.(check bool) "unread head" true
            (Wire_keeper_git_changes.equal_work_folder_head f2.head Unread)
      | _ -> Alcotest.fail "expected 3 folders")

let test_work_folders_rejects_malformed () =
  let bad_cases =
    [
      ("unknown state", {|{"folders":[{"path":"","state":"rebasing","branch":null}],"complete":true}|});
      ("branch state missing branch", {|{"folders":[{"path":"","state":"branch","branch":null}],"complete":true}|});
      ("branch state blank branch", {|{"folders":[{"path":"","state":"branch","branch":"   "}],"complete":true}|});
      ("detached with non-null branch", {|{"folders":[{"path":"","state":"detached","branch":"main"}],"complete":true}|});
      ("unread with non-null branch", {|{"folders":[{"path":"","state":"unread","branch":"main"}],"complete":true}|});
      ("missing complete", {|{"folders":[]}|});
      ("non-bool complete", {|{"folders":[],"complete":"yes"}|});
      ("non-list folders", {|{"folders":{},"complete":true}|});
      ("duplicate checkout", {|{"folders":[{"path":"","state":"detached","branch":null},{"path":"","state":"branch","branch":"main"}],"complete":true}|});
      ("noncanonical checkout", {|{"folders":[{"path":"repo/../else","state":"detached","branch":null}],"complete":true}|});
      ("missing path", {|{"folders":[{"state":"detached","branch":null}],"complete":true}|});
      ("non-object root", {|[]|});
    ]
  in
  List.iter
    (fun (label, raw) ->
      check_error label
        (Wire_keeper_git_changes.decode_work_folders (parse raw)))
    bad_cases

let test_folder_changes_valid_variants () =
  let since_fork_raw =
    {|{
      "root": "repo-a",
      "uncommitted": {
        "files": [
          {"path": "repo-a/a.ml", "change": "added"},
          {"path": "repo-a/m.ml", "change": "modified"},
          {"path": "repo-a/d.ml", "change": "deleted"},
          {"path": "repo-a/t.ml", "change": "type_changed"},
          {"path": "repo-a/n.ml", "change": "new"},
          {"path": "repo-a/u.ml", "change": "unmerged"},
          {"path": "repo-a/sub", "change": "repository"}
        ],
        "total": 9,
        "withheld": 2
      },
      "committed": {
        "kind": "since_fork",
        "default_branch": "main",
        "fork": "abcdef123456",
        "changes": {
          "files": [
            {"path": "repo-a/c1.ml", "change": "added"},
            {"path": "repo-a/c2.ml", "change": "modified"},
            {"path": "repo-a/c3.ml", "change": "deleted"},
            {"path": "repo-a/c4.ml", "change": "type_changed"}
          ],
          "total": 4,
          "withheld": 0
        }
      }
    }|}
  in
  (match Wire_keeper_git_changes.decode_folder_changes (parse since_fork_raw) with
  | Error msg -> Alcotest.fail ("expected valid since_fork: " ^ msg)
  | Ok fc ->
      Alcotest.(check string) "root" "repo-a" fc.root;
      Alcotest.(check int) "uncommitted listed" 7 (List.length fc.uncommitted.files);
      Alcotest.(check int) "uncommitted total" 9 fc.uncommitted.total;
      Alcotest.(check int) "uncommitted withheld" 2 fc.uncommitted.withheld;
      (match fc.committed with
      | Since_fork { default_branch; fork; changes } ->
          Alcotest.(check string) "default_branch" "main" default_branch;
          Alcotest.(check string) "fork" "abcdef123456" fork;
          Alcotest.(check int) "committed count" 4 (List.length changes.files)
      | Nothing_shared _ | Fork_not_fetched _ | Since_unknown -> Alcotest.fail "expected Since_fork"));

  let nothing_shared_raw =
    {|{
      "root": "",
      "uncommitted": {"files": [], "total": 0, "withheld": 0},
      "committed": {"kind": "nothing_shared", "default_branch": "main"}
    }|}
  in
  (match Wire_keeper_git_changes.decode_folder_changes (parse nothing_shared_raw) with
  | Error msg -> Alcotest.fail ("expected valid nothing_shared: " ^ msg)
  | Ok { root; committed = Nothing_shared { default_branch }; _ } ->
      Alcotest.(check string) "empty root" "" root;
      Alcotest.(check string) "default_branch" "main" default_branch
  | Ok _ -> Alcotest.fail "expected Nothing_shared");

  (match
     Wire_keeper_git_changes.decode_folder_changes
       (parse
          {|{
      "root": "",
      "uncommitted": {"files": [], "total": 0, "withheld": 0},
      "committed": {"kind": "fork_not_fetched", "default_branch": "main"}
    }|})
   with
  | Error msg -> Alcotest.fail ("expected valid fork_not_fetched: " ^ msg)
  | Ok { committed = Fork_not_fetched { default_branch }; _ } ->
      Alcotest.(check string) "default_branch" "main" default_branch
  | Ok _ -> Alcotest.fail "expected Fork_not_fetched");

  let since_unknown_raw =
    {|{
      "root": "",
      "uncommitted": {"files": [], "total": 0, "withheld": 0},
      "committed": {"kind": "since_unknown"}
    }|}
  in
  match Wire_keeper_git_changes.decode_folder_changes (parse since_unknown_raw) with
  | Error msg -> Alcotest.fail ("expected valid since_unknown: " ^ msg)
  | Ok { committed = Since_unknown; _ } -> ()
  | Ok _ -> Alcotest.fail "expected Since_unknown"

let test_distinct_changes_at_one_path () =
  let body =
    parse {|{"root":"work tree","uncommitted":{"files":[
      {"path":"work tree/a","change":"deleted"},
      {"path":"work tree/a","change":"new"}
    ],"total":2,"withheld":1},"committed":{"kind":"since_unknown"}}|}
  in
  match Wire_keeper_git_changes.decode_folder_changes body with
  | Ok { uncommitted = { files = [ { change = Tracked Deleted; _ };
                                    { change = New_file; _ } ]; withheld = 1; _ }; _ } ->
      ()
  | Ok _ -> Alcotest.fail "distinct changes or withheld count lost"
  | Error reason -> Alcotest.fail reason

let test_folder_changes_rejects_malformed () =
  let bad_cases =
    [
      ( "unknown uncommitted kind",
        {|{"root":"","uncommitted":{"files":[{"path":"a","change":"renamed"}],"total":1,"withheld":0},"committed":{"kind":"since_unknown"}}|} );
      ( "uncommitted-only kind inside committed",
        {|{"root":"","uncommitted":{"files":[],"total":0,"withheld":0},"committed":{"kind":"since_fork","default_branch":"main","fork":"abc","changes":{"files":[{"path":"a","change":"new"}],"total":1,"withheld":0}}}|} );
      ( "repository inside committed",
        {|{"root":"","uncommitted":{"files":[],"total":0,"withheld":0},"committed":{"kind":"since_fork","default_branch":"main","fork":"abc","changes":{"files":[{"path":"a","change":"repository"}],"total":1,"withheld":0}}}|} );
      ( "unknown committed kind",
        {|{"root":"","uncommitted":{"files":[],"total":0,"withheld":0},"committed":{"kind":"rebase_base"}}|} );
      ( "since_fork missing fork",
        {|{"root":"","uncommitted":{"files":[],"total":0,"withheld":0},"committed":{"kind":"since_fork","default_branch":"main","changes":{"files":[],"total":0,"withheld":0}}}|} );
      ( "nothing_shared blank default_branch",
        {|{"root":"","uncommitted":{"files":[],"total":0,"withheld":0},"committed":{"kind":"nothing_shared","default_branch":" "}}|} );
      ( "negative total",
        {|{"root":"","uncommitted":{"files":[],"total":-1,"withheld":0},"committed":{"kind":"since_unknown"}}|} );
      ( "negative withheld",
        {|{"root":"","uncommitted":{"files":[],"total":0,"withheld":-1},"committed":{"kind":"since_unknown"}}|} );
      ( "total smaller than listed files",
        {|{"root":"","uncommitted":{"files":[{"path":"a","change":"modified"}],"total":0,"withheld":0},"committed":{"kind":"since_unknown"}}|} );
      ( "empty file path",
        {|{"root":"","uncommitted":{"files":[{"path":"","change":"modified"}],"total":1,"withheld":0},"committed":{"kind":"since_unknown"}}|} );
      ( "duplicate root",
        {|{"root":"","root":"other","uncommitted":{"files":[],"total":0,"withheld":0},"committed":{"kind":"since_unknown"}}|} );
      ( "sibling checkout shares name prefix",
        {|{"root":"repo","uncommitted":{"files":[{"path":"repo-2/a","change":"new"}],"total":1,"withheld":0},"committed":{"kind":"since_unknown"}}|} );
      ( "uncommitted outside root",
        {|{"root":"","uncommitted":{"files":[{"path":"/a","change":"new"}],"total":1,"withheld":0},"committed":{"kind":"since_unknown"}}|} );
      ( "committed file outside checkout",
        {|{"root":"repo","uncommitted":{"files":[],"total":0,"withheld":0},"committed":{"kind":"since_fork","default_branch":"main","fork":"abc","changes":{"files":[{"path":"repo/../b","change":"added"}],"total":1,"withheld":0}}}|} );
      ( "missing root",
        {|{"uncommitted":{"files":[],"total":0,"withheld":0},"committed":{"kind":"since_unknown"}}|} );
    ]
  in
  List.iter
    (fun (label, raw) ->
      check_error label
        (Wire_keeper_git_changes.decode_folder_changes (parse raw)))
    bad_cases

let test_patchbay_runs_valid () =
  let raw =
    {|{
      "data": {
        "patchbay": {
          "groups": [
            {
              "id": "grp-core",
              "name": "Core Team",
              "checkRuns": {
                "__typename": "PatchbayCheckRunsListing",
                "unreadableRows": 1,
                "endVerified": false,
                "runs": [
                  {
                    "id": "cr-1",
                    "check": "unit-tests",
                    "keeper": "alpha",
                    "task": "task-1",
                    "runner": "sandbox",
                    "startedAt": 1700000100.0,
                    "timeoutSec": 120,
                    "status": {
                      "__typename": "PatchbayCheckRunRunning",
                      "stopRequestedBy": "OPERATOR"
                    }
                  },
                  {
                    "id": "cr-2",
                    "check": "lint",
                    "keeper": "beta",
                    "task": "",
                    "runner": "local",
                    "startedAt": 1700000000.0,
                    "timeoutSec": 60,
                    "status": {
                      "__typename": "PatchbayCheckRunEnded",
                      "endedAt": 1700000050.0,
                      "ending": "PASSED",
                      "failedSteps": [],
                      "progress": "SHRUNK",
                      "sentence": "all green"
                    }
                  },
                  {
                    "id": "cr-3",
                    "check": "build",
                    "keeper": "gamma",
                    "task": "task-2",
                    "runner": "docker",
                    "startedAt": 1700000010.0,
                    "timeoutSec": 300,
                    "status": {
                      "__typename": "PatchbayCheckRunEnded",
                      "endedAt": 1700000310.0,
                      "ending": "TIMED_OUT",
                      "failedSteps": ["compile"],
                      "progress": "NOT_SHRINKING",
                      "sentence": null
                    }
                  },
                  {
                    "id": "cr-4",
                    "check": "e2e",
                    "keeper": "delta",
                    "task": "task-3",
                    "runner": "docker",
                    "startedAt": 1700000020.0,
                    "timeoutSec": 60,
                    "status": {
                      "__typename": "PatchbayCheckRunEnded",
                      "endedAt": 1700000040.0,
                      "ending": "CANCELLED_BY_KEEPER",
                      "failedSteps": [],
                      "progress": "FIRST",
                      "sentence": null
                    }
                  },
                  {
                    "id": "cr-5",
                    "check": "audit",
                    "keeper": "epsilon",
                    "task": "task-4",
                    "runner": "docker",
                    "startedAt": 1700000030.0,
                    "timeoutSec": 60,
                    "status": {
                      "__typename": "PatchbayCheckRunEnded",
                      "endedAt": 1700000045.0,
                      "ending": "NO_VERDICT",
                      "failedSteps": [],
                      "progress": "UNREAD",
                      "sentence": null
                    }
                  },
                  {
                    "id": "cr-6",
                    "check": "render",
                    "keeper": "zeta",
                    "task": "task-5",
                    "runner": "docker",
                    "startedAt": 1700000035.0,
                    "timeoutSec": 60,
                    "status": {
                      "__typename": "PatchbayCheckRunEnded",
                      "endedAt": 1700000055.0,
                      "ending": "STOPPED",
                      "failedSteps": ["render", "overlap"],
                      "progress": "NOT_SHRINKING",
                      "sentence": "failed steps did not shrink"
                    }
                  },
                  {
                    "id": "cr-7",
                    "check": "cut",
                    "keeper": "eta",
                    "task": "task-6",
                    "runner": "docker",
                    "startedAt": 1700000040.0,
                    "timeoutSec": 60,
                    "status": {
                      "__typename": "PatchbayCheckRunEnded",
                      "endedAt": 1700000050.0,
                      "ending": "INTERRUPTED",
                      "failedSteps": [],
                      "progress": null,
                      "sentence": null
                    }
                  }
                ]
              }
            },
            {
              "id": "grp-offline",
              "name": "Offline Group",
              "checkRuns": {
                "__typename": "PatchbayCheckRunsUnavailable",
                "reason": "record unreadable"
              }
            }
          ]
        }
      }
    }|}
  in
  Alcotest.(check bool) "patchbay path uses /graphql" true
    (String.starts_with ~prefix:"/graphql?query=" Wire_patchbay_runs.patchbay_runs_path);
  match Wire_patchbay_runs.decode_patchbay_runs (parse raw) with
  | Error msg -> Alcotest.fail ("expected valid patchbay runs: " ^ msg)
  | Ok { groups = [ g1; g2 ] } -> (
      Alcotest.(check string) "group 1 id" "grp-core" g1.group_id;
      Alcotest.(check string) "group 1 name" "Core Team" g1.group_name;
      (match g1.check_runs with
      | Check_runs_listing
          { runs = [ r1; r2; r3; r4; r5; r6; r7 ]; unreadable_rows; end_verified }
        ->
          Alcotest.(check int) "unreadable_rows" 1 unreadable_rows;
          Alcotest.(check bool) "end_verified" false end_verified;
          (match r1.status with
          | Running { stop_requested_by = Some Canceller_operator } -> ()
          | Running _ | Ended _ -> Alcotest.fail "r1 expected Running(Operator)");
          (match r2.status with
          | Ended { ending = Passed; progress = Some Progress_shrunk; sentence = Some "all green"; _ } -> ()
          | Running _ | Ended _ -> Alcotest.fail "r2 expected Ended(Passed)");
          (match r3.status with
          | Ended { ending = Failed Ending_timed_out; failed_steps = [ "compile" ]; _ } -> ()
          | Running _ | Ended _ -> Alcotest.fail "r3 expected Ended(Failed Timed_out)");
          (match r4.status with
          | Ended { ending = Stopped Ending_cancelled_by_keeper; _ } -> ()
          | Running _ | Ended _ -> Alcotest.fail "r4 expected Ended(Stopped Cancelled_by_keeper)");
          (match r5.status with
          | Ended { ending = No_verdict Ending_no_verdict; progress = Some Progress_unread; _ } -> ()
          | Running _ | Ended _ -> Alcotest.fail "r5 expected Ended(No_verdict Ending_no_verdict)");
          (match r6.status with
          | Ended
              {
                ending = Failed Ending_stopped;
                failed_steps = [ "render"; "overlap" ];
                progress = Some Progress_not_shrinking;
                sentence = Some "failed steps did not shrink";
                _;
              } ->
              ()
          | Running _ | Ended _ ->
              Alcotest.fail "r6 expected STOPPED classified as Failed Ending_stopped");
          (match r7.status with
          | Ended { ending = No_verdict Ending_interrupted; _ } -> ()
          | Running _ | Ended _ ->
              Alcotest.fail "r7 expected INTERRUPTED classified as No_verdict Ending_interrupted")
      | Check_runs_listing _ | Check_runs_unavailable _ ->
          Alcotest.fail "g1 expected Check_runs_listing with 7 runs");
      match g2.check_runs with
      | Check_runs_unavailable { reason } ->
          Alcotest.(check string) "g2 unavailable reason" "record unreadable" reason
      | Check_runs_listing _ -> Alcotest.fail "g2 expected Check_runs_unavailable")
  | Ok _ -> Alcotest.fail "expected 2 groups"

let test_patchbay_runs_rejects_malformed () =
  let bad_cases =
    [
      ("GraphQL errors", {|{"errors":[{"message":"denied"}],"data":null}|});
      ("unknown checkRuns typename", {|{"data":{"patchbay":{"groups":[{"id":"g","name":"G","checkRuns":{"__typename":"PatchbayCheckRunsFuture","reason":"x"}}]}}}|});
      ("unknown status typename", {|{"data":{"patchbay":{"groups":[{"id":"g","name":"G","checkRuns":{"__typename":"PatchbayCheckRunsListing","unreadableRows":0,"endVerified":true,"runs":[{"id":"r","check":"c","keeper":"k","task":"","runner":"r","startedAt":1.0,"timeoutSec":10,"status":{"__typename":"PatchbayCheckRunPending"}}]}}]}}}|});
      ("unknown ending enum", {|{"data":{"patchbay":{"groups":[{"id":"g","name":"G","checkRuns":{"__typename":"PatchbayCheckRunsListing","unreadableRows":0,"endVerified":true,"runs":[{"id":"r","check":"c","keeper":"k","task":"","runner":"r","startedAt":1.0,"timeoutSec":10,"status":{"__typename":"PatchbayCheckRunEnded","endedAt":2.0,"ending":"MAYBE","failedSteps":[],"progress":null,"sentence":null}}]}}]}}}|});
      ("unknown canceller enum", {|{"data":{"patchbay":{"groups":[{"id":"g","name":"G","checkRuns":{"__typename":"PatchbayCheckRunsListing","unreadableRows":0,"endVerified":true,"runs":[{"id":"r","check":"c","keeper":"k","task":"","runner":"r","startedAt":1.0,"timeoutSec":10,"status":{"__typename":"PatchbayCheckRunRunning","stopRequestedBy":"SYSTEM"}}]}}]}}}|});
      ("negative unreadableRows", {|{"data":{"patchbay":{"groups":[{"id":"g","name":"G","checkRuns":{"__typename":"PatchbayCheckRunsListing","unreadableRows":-1,"endVerified":true,"runs":[]}}]}}}|});
      ("negative timeoutSec", {|{"data":{"patchbay":{"groups":[{"id":"g","name":"G","checkRuns":{"__typename":"PatchbayCheckRunsListing","unreadableRows":0,"endVerified":true,"runs":[{"id":"r","check":"c","keeper":"k","task":"","runner":"r","startedAt":1.0,"timeoutSec":-5,"status":{"__typename":"PatchbayCheckRunRunning","stopRequestedBy":null}}]}}]}}}|});
      ("blank run id", {|{"data":{"patchbay":{"groups":[{"id":"g","name":"G","checkRuns":{"__typename":"PatchbayCheckRunsListing","unreadableRows":0,"endVerified":true,"runs":[{"id":"  ","check":"c","keeper":"k","task":"","runner":"r","startedAt":1.0,"timeoutSec":10,"status":{"__typename":"PatchbayCheckRunRunning","stopRequestedBy":null}}]}}]}}}|});
      ("blank unavailable reason", {|{"data":{"patchbay":{"groups":[{"id":"g","name":"G","checkRuns":{"__typename":"PatchbayCheckRunsUnavailable","reason":"   "}}]}}}|});
    ]
  in
  List.iter
    (fun (label, raw) ->
      check_error label (Wire_patchbay_runs.decode_patchbay_runs (parse raw)))
    bad_cases

let () =
  Alcotest.run "wire_keeper_git_changes_and_patchbay_runs"
    [
      ( "keeper_git_changes",
        [
          Alcotest.test_case "URL paths" `Quick test_git_paths;
          Alcotest.test_case "work_folders valid" `Quick test_work_folders_valid;
          Alcotest.test_case "work_folders strict reject" `Quick
            test_work_folders_rejects_malformed;
          Alcotest.test_case "folder_changes valid variants" `Quick
            test_folder_changes_valid_variants;
          Alcotest.test_case "separate changes for the same path survive" `Quick
            test_distinct_changes_at_one_path;
          Alcotest.test_case "folder_changes strict reject" `Quick
            test_folder_changes_rejects_malformed;
        ] );
      ( "patchbay_runs",
        [
          Alcotest.test_case "patchbay runs valid" `Quick test_patchbay_runs_valid;
          Alcotest.test_case "patchbay runs strict reject" `Quick
            test_patchbay_runs_rejects_malformed;
        ] );
    ]
