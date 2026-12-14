(** Tests for {!Dashboard_verification} — Mission detail projection of
    verification requests.

    The projection reads the request files through
    [Verification.list_projected] from the explicitly supplied base path. Tests use a throwaway temp dir so
    they stay independent from whatever is sitting in the user's real
    [.masc/verifications/] directory. *)

(* Mirage_crypto_rng is consumed by Verification.generate_id. *)
let () = Mirage_crypto_rng_unix.use_default ()

module V = Masc.Verification
module S = Masc.Verification_summary
module D = Dashboard_verification
module P = Masc.Verification_requests_page
module FD = Keeper_fd_pressure

(* ── Fixture helpers ────────────────────────────────── *)

let rec rm_rf path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Sys.readdir path |> Array.iter (fun name -> rm_rf (Filename.concat path name));
      Unix.rmdir path
    end else
      Sys.remove path

let snapshot_config_input name =
  Sys.getenv_opt name, Config_boot_overrides.get_opt name

let override_config_input name value =
  match Sys.getenv_opt name with
  | Some _ -> Unix.putenv name value
  | None -> Config_boot_overrides.set name value

let restore_config_input name (prior_env, prior_boot) =
  match prior_env with
  | Some v -> Unix.putenv name v
  | None ->
      (match prior_boot with
       | Some v -> Config_boot_overrides.set name v
       | None -> Config_boot_overrides.clear name)

let restore_process_config_input name (prior_env, prior_boot) =
  (match prior_env with
   | Some v -> Unix.putenv name v
   | None -> Unix.putenv name "");
  match prior_boot with
  | Some v -> Config_boot_overrides.set name v
  | None -> Config_boot_overrides.clear name

(** Create an isolated MASC base_path for the duration of [f].
    Restores [MASC_BASE_PATH] afterwards so
    subsequent tests in the same binary see the original value. *)
let with_temp_base_path f =
  let dir = Filename.temp_dir "masc_dashboard_verify_test" "" in
  let prior_base = snapshot_config_input "MASC_BASE_PATH" in
  override_config_input "MASC_BASE_PATH" dir;
  let cleanup () =
    restore_config_input "MASC_BASE_PATH" prior_base;
    rm_rf dir
  in
  Fun.protect ~finally:cleanup (fun () -> f dir)

let test_config_input_override_restores_boot_override () =
  let name = "MASC_TEST_DASHBOARD_VERIFICATION_BOOT_OVERRIDE" in
  let original = snapshot_config_input name in
  Fun.protect ~finally:(fun () -> restore_config_input name original) (fun () ->
    if Option.is_some (Sys.getenv_opt name) then
      Alcotest.fail (Printf.sprintf "%s unexpectedly set in test env" name);
    Config_boot_overrides.set name "before";
    let snapshot = snapshot_config_input name in
    override_config_input name "during";
    Alcotest.(check (option string)) "process env remains unset"
      None (Sys.getenv_opt name);
    Alcotest.(check (option string)) "boot override set"
      (Some "during") (Config_boot_overrides.get_opt name);
    restore_config_input name snapshot;
    Alcotest.(check (option string)) "process env still unset"
      None (Sys.getenv_opt name);
    Alcotest.(check (option string)) "boot override restored"
      (Some "before") (Config_boot_overrides.get_opt name))

(* The submit boundary replaces [submitted_evidence] with the materialized
   snapshot, so fixtures must carry snapshot items rather than the producer's
   raw reference strings. An artifact item projects back to its reference, which
   keeps every caller's expected list unchanged. *)
let evidence_snapshot_item reference =
  `Assoc [
    ("kind", `String "artifact");
    ("reference", `String reference);
    ("content", `String "");
    ("bytes", `Int 0);
  ]

let create_pending_request_with_artifacts ~required_artifacts ~base_path ~task_id
    ~worker ~criteria ~evidence =
  let output = `Assoc [
    ("required_artifacts",
     `List (List.map (fun s -> `String s) required_artifacts));
    ("submitted_evidence", `List (List.map evidence_snapshot_item evidence));
    ("task_title", `String (Printf.sprintf "title for %s" task_id));
  ] in
  match V.create_request ~base_path ~task_id ~output ~criteria ~worker () with
  | Ok req -> req
  | Error e -> Alcotest.fail (Printf.sprintf "create_request failed: %s" e)

let create_pending_request ~base_path ~task_id ~worker ~criteria ~evidence =
  create_pending_request_with_artifacts
    ~required_artifacts:[]
    ~base_path
    ~task_id
    ~worker
    ~criteria
    ~evidence

let member key j = Yojson.Safe.Util.member key j

let test_temp_base_path_overrides_and_restores_env_inputs () =
  let prior_base = snapshot_config_input "MASC_BASE_PATH" in
  Fun.protect
    ~finally:(fun () ->
      restore_process_config_input "MASC_BASE_PATH" prior_base)
    (fun () ->
      let original_base =
        Filename.concat (Filename.get_temp_dir_name ())
          "masc-dashboard-verify-original-base"
      in
      Unix.putenv "MASC_BASE_PATH" original_base;
      with_temp_base_path (fun base_path ->
        Alcotest.(check (option string)) "base path overridden"
          (Some base_path) (Sys.getenv_opt "MASC_BASE_PATH");
        let _ =
          create_pending_request ~base_path ~task_id:"task-env-override"
            ~worker:"keeper-alpha" ~criteria:[ "env isolated" ]
            ~evidence:["ref-env"]
        in
        let j = D.requests_json ~base_path () in
        match member "total" j with
        | `Int 1 -> ()
        | `Int n ->
            Alcotest.fail
              (Printf.sprintf "expected temp base_path request, got %d" n)
        | _ -> Alcotest.fail "total not int");
      Alcotest.(check (option string)) "base path restored"
        (Some original_base) (Sys.getenv_opt "MASC_BASE_PATH"))

(* ── Tests ──────────────────────────────────────────── *)

let test_requests_json_shape () =
  with_temp_base_path (fun base_path ->
    let _req = create_pending_request_with_artifacts ~base_path
        ~task_id:"task-shape"
        ~worker:"keeper-alpha"
        ~criteria:[
          "Must reduce FD leak";
          "Must pass integration tests";
        ]
        ~required_artifacts:[
          "artifact://required-report";
          "artifact://required-test-log";
        ]
        ~evidence:["trace://submitted-runtime-proof"] in
    let j = D.requests_json ~base_path () in
    (* Envelope: updated_at, total, requests *)
    (match member "updated_at" j with
     | `String _ -> ()
     | _ -> Alcotest.fail "updated_at should be string");
    (match member "total" j with
     | `Int n ->
         Alcotest.(check int) "total = 1" 1 n
     | _ -> Alcotest.fail "total should be int");
    let reqs = match member "requests" j with
      | `List xs -> xs
      | _ -> Alcotest.fail "requests should be list"
    in
    Alcotest.(check int) "one request" 1 (List.length reqs);
    let r = List.hd reqs in
    (* Required per-request fields *)
    let required_string_fields = [
      "request_id"; "task_id"; "task_title"; "created_at"; "submitted_by";
    ] in
    List.iter (fun key ->
      match member key r with
      | `String _ -> ()
      | _ ->
          Alcotest.fail
            (Printf.sprintf "%s should be string, got %s"
               key (Yojson.Safe.to_string (member key r)))
    ) required_string_fields;
    (* List fields *)
    (match member "completion_contract" r with
     | `List items ->
         Alcotest.(check int) "completion_contract len"
           2 (List.length items);
         List.iter (function
           | `String _ -> ()
           | _ -> Alcotest.fail "contract entry must be string"
         ) items
     | _ -> Alcotest.fail "completion_contract should be list");
    (match member "required_artifacts" r with
     | `List items ->
         Alcotest.(check (list string)) "required artifacts stay distinct"
           ["artifact://required-report"; "artifact://required-test-log"]
           (List.map Yojson.Safe.Util.to_string items);
         Alcotest.(check int) "required_artifacts len"
           2 (List.length items);
         List.iter (function
           | `String _ -> ()
           | _ -> Alcotest.fail "required artifact entry must be string"
         ) items
     | _ -> Alcotest.fail "required_artifacts should be list");
    (match member "submitted_evidence" r with
     | `List items ->
         Alcotest.(check (list string)) "submitted evidence stays distinct"
           ["trace://submitted-runtime-proof"]
           (List.map Yojson.Safe.Util.to_string items)
     | _ -> Alcotest.fail "submitted_evidence should be list");
    Alcotest.(check bool) "valid empty/non-empty evidence has no projection error"
      true (member "evidence_projection_error" r = `Null);
    (match member "submitted_by" r with
     | `String "keeper-alpha" -> ()
     | _ -> Alcotest.fail "submitted_by mismatch");
    (* task_title is pulled from the submit envelope so the UI detail cell
       has a fallback when contract and evidence are empty. *)
    (match member "task_title" r with
     | `String "title for task-shape" -> ()
     | `String s ->
         Alcotest.fail (Printf.sprintf "task_title mismatch: got %S" s)
     | _ -> Alcotest.fail "task_title should be string"))

let test_requests_json_uses_explicit_base_path_not_env () =
  let workspace_base = Filename.temp_dir "masc_dashboard_verify_workspace" "" in
  let env_base = Filename.temp_dir "masc_dashboard_verify_env" "" in
  let prior_base = snapshot_config_input "MASC_BASE_PATH" in
  override_config_input "MASC_BASE_PATH" env_base;
  Fun.protect
    ~finally:(fun () ->
      restore_config_input "MASC_BASE_PATH" prior_base;
      rm_rf workspace_base;
      rm_rf env_base)
    (fun () ->
      let _ =
        create_pending_request ~base_path:workspace_base
          ~task_id:"task-workspace"
          ~worker:"keeper-workspace"
          ~criteria:[ "workspace criterion" ]
          ~evidence:["ref-workspace"]
      in
      let _ =
        create_pending_request ~base_path:env_base
          ~task_id:"task-env"
          ~worker:"keeper-env"
          ~criteria:[ "env criterion" ]
          ~evidence:["ref-env"]
      in
      let j = D.requests_json ~base_path:workspace_base () in
      Alcotest.(check int) "explicit base path total"
        1
        (match member "total" j with
         | `Int n -> n
         | _ -> Alcotest.fail "total should be int");
      match member "requests" j with
      | `List [row] ->
          Alcotest.(check string) "workspace task visible"
            "task-workspace"
            (match member "task_id" row with
             | `String value -> value
             | _ -> Alcotest.fail "task_id should be string")
      | _ -> Alcotest.fail "expected one explicit-base request")

let test_task_id_filter () =
  with_temp_base_path (fun base_path ->
    let _ = create_pending_request ~base_path
        ~task_id:"task-A" ~worker:"alpha"
        ~criteria:[ "A criterion" ] ~evidence:["ref-A"] in
    let _ = create_pending_request ~base_path
        ~task_id:"task-A" ~worker:"alpha"
        ~criteria:[ "A criterion 2" ] ~evidence:["ref-A2"] in
    let _ = create_pending_request ~base_path
        ~task_id:"task-B" ~worker:"beta"
        ~criteria:[ "B criterion" ] ~evidence:["ref-B"] in

    (* Unfiltered: all 3 requests *)
    let j_all = D.requests_json ~base_path () in
    (match member "total" j_all with
     | `Int 3 -> ()
     | `Int n ->
         Alcotest.fail (Printf.sprintf "expected 3 total, got %d" n)
     | _ -> Alcotest.fail "total not int");

    (* Filter task_id="task-A": exactly 2 requests, all with task_id = task-A *)
    let j_a = D.requests_json ~base_path ~task_id:"task-A" () in
    (match member "total" j_a with
     | `Int 2 -> ()
     | `Int n ->
         Alcotest.fail (Printf.sprintf "expected 2 for task-A, got %d" n)
     | _ -> Alcotest.fail "total not int");
    (match member "requests" j_a with
     | `List reqs ->
         List.iter (fun r ->
           match member "task_id" r with
           | `String "task-A" -> ()
           | `String s ->
               Alcotest.fail
                 (Printf.sprintf "expected task-A, got %s" s)
           | _ -> Alcotest.fail "task_id not string"
         ) reqs
     | _ -> Alcotest.fail "requests not list");

    (* Filter task_id="nonexistent": 0 entries *)
    let j_none = D.requests_json ~base_path ~task_id:"task-missing" () in
    (match member "total" j_none with
     | `Int 0 -> ()
     | `Int n ->
         Alcotest.fail (Printf.sprintf "expected 0, got %d" n)
     | _ -> Alcotest.fail "total not int");
    (match member "requests" j_none with
     | `List [] -> ()
     | `List _ -> Alcotest.fail "expected empty list"
     | _ -> Alcotest.fail "requests not list"))

(* [request_kind], [request_summary] and [next_action] were projected here
   until this row was written. Nothing produced them: [submit_request_spec] is
   the only caller of [Verification.create_request] outside tests, and it set
   the three to the literals "normal", "" and "". The only place
   "conflict_triage" appeared in the repository was the reader that matched on
   it, and the only place the other two were non-empty was the test that hand
   built an [output] to feed the reader its own vocabulary back.

   What survives is the field the queue actually reads. *)
let test_requests_json_carries_the_task_title () =
  with_temp_base_path (fun base_path ->
    let output =
      `Assoc [
        ("required_artifacts", `List [`String "artifact://required-A"]);
        ("submitted_evidence", `List [`String "trace://submitted-A"]);
        ("task_title", `String "conflict task");
      ]
    in
    let req =
      match V.create_request ~base_path ~task_id:"task-conflict" ~output
              ~criteria:[ "tests pass" ] ~worker:"keeper-alpha" () with
      | Ok req -> req
      | Error e -> Alcotest.fail (Printf.sprintf "create_request failed: %s" e)
    in
    let j = D.requests_json ~base_path ~task_id:"task-conflict" () in
    let row =
      match member "requests" j with
      | `List [row] -> row
      | _ -> Alcotest.fail "expected one request row"
    in
    (match member "request_id" row with
     | `String id when id = req.id -> ()
     | _ -> Alcotest.fail "request_id mismatch");
    (match member "task_title" row with
     | `String "conflict task" -> ()
     | _ -> Alcotest.fail "task_title mismatch");
    List.iter
      (fun field ->
        match member field row with
        | `Null -> ()
        | _ ->
          Alcotest.failf "%s is projected again and nothing produces it" field)
      [ "request_kind"; "request_summary"; "next_action" ])

(* Edges the live store does not currently hold but the writer can produce: an
   empty snapshot, an invalid-reference item that carries no reference at all,
   and a kind this module never writes. The first two must project; the third
   must fail the whole array rather than silently drop one item. *)
let test_requests_json_snapshot_projection_edges () =
  let row_for ?(required_artifacts = `List []) ~task_id items =
    with_temp_base_path (fun base_path ->
      let output =
        `Assoc [
          ("required_artifacts", required_artifacts);
          ("submitted_evidence", `List items);
        ]
      in
      (match V.create_request ~base_path ~task_id ~output ~criteria:[]
               ~worker:"keeper-alpha" () with
       | Ok _ -> ()
       | Error e -> Alcotest.fail (Printf.sprintf "create_request failed: %s" e));
      match member "requests" (D.requests_json ~base_path ()) with
      | `List [row] -> row
      | _ -> Alcotest.fail "expected one request")
  in
  let evidence row =
    member "submitted_evidence" row |> Yojson.Safe.Util.to_list
    |> List.map Yojson.Safe.Util.to_string
  in
  let error row =
    match member "evidence_projection_error" row with
    | `String s -> Some s
    | _ -> None
  in
  let empty = row_for ~task_id:"task-empty-evidence" [] in
  Alcotest.(check (list string)) "empty snapshot projects empty" [] (evidence empty);
  Alcotest.(check (option string)) "empty snapshot is not an error" None (error empty);
  let partial = row_for ~required_artifacts:(`Int 7) ~task_id:"task-partial" [] in
  Alcotest.(check string) "the required artifacts carry their own read failure"
    "malformed current-schema field \"required_artifacts\": expected an array of strings"
    (Yojson.Safe.Util.to_string (member "required_artifacts_error" partial));
  Alcotest.(check bool) "the empty submission evidence has an explicit successful read"
    true (List.assoc_opt "submitted_evidence_error" (Yojson.Safe.Util.to_assoc partial) = Some `Null);
  Alcotest.(check (list string)) "the confirmed empty list remains available" [] (evidence partial);
  let no_ref =
    row_for ~task_id:"task-invalid-reference"
      [ `Assoc [
          ("kind", `String "artifact_unreadable");
          ("reason", `Assoc [("code", `String "invalid_reference")]);
        ] ]
  in
  Alcotest.(check (list string)) "reference-less unreadable still names its reason"
    ["(unreadable: invalid_reference)"] (evidence no_ref);
  let unknown =
    row_for ~task_id:"task-unknown-kind"
      [ `Assoc [("kind", `String "hologram"); ("content", `String "x")] ]
  in
  Alcotest.(check (list string)) "unknown kind projects nothing" [] (evidence unknown);
  Alcotest.(check (option string)) "unknown kind fails the whole array"
    (Some
       ("malformed current-schema field \"submitted_evidence\": "
        ^ "unknown submitted evidence snapshot kind \"hologram\""))
    (error unknown);
  (* The identity surface and the authority-scoped payload route read the same
     persisted bytes. An artifact item carrying a reference but no payload
     metadata is rejected by the payload decoder, so naming it here would tell
     an operator that evidence exists which that route cannot serve. *)
  let artifact_without_payload =
    row_for ~task_id:"task-artifact-missing-payload"
      [ `Assoc [
          ("kind", `String "artifact");
          ("reference", `String "artifact:repos/demo/main.ml");
        ] ]
  in
  Alcotest.(check (list string))
    "artifact missing payload metadata is not named"
    [] (evidence artifact_without_payload);
  Alcotest.(check bool)
    "artifact missing payload metadata fails the array"
    true
    (error artifact_without_payload <> None);
  Alcotest.(check bool) "the failure belongs only to the submitted evidence"
    true (List.assoc_opt "required_artifacts_error" (Yojson.Safe.Util.to_assoc artifact_without_payload) = Some `Null
          && member "submitted_evidence_error" artifact_without_payload
             = member "evidence_projection_error" artifact_without_payload)

let test_requests_json_surfaces_evidence_projection_error () =
  with_temp_base_path (fun base_path ->
    let output =
      `Assoc [
        ("submitted_evidence", `List [
          `String "trace://must-not-be-partially-projected";
          `Int 7;
        ]);
      ]
    in
    let _req =
      match V.create_request ~base_path ~task_id:"task-malformed-evidence"
              ~output ~criteria:[] ~worker:"keeper-alpha" () with
      | Ok req -> req
      | Error e -> Alcotest.fail (Printf.sprintf "create_request failed: %s" e)
    in
    let row =
      match member "requests" (D.requests_json ~base_path ()) with
      | `List [row] -> row
      | _ -> Alcotest.fail "expected one malformed evidence request"
    in
    Alcotest.(check (list string)) "missing required artifacts project empty"
      [] (member "required_artifacts" row |> Yojson.Safe.Util.to_list
          |> List.map Yojson.Safe.Util.to_string);
    Alcotest.(check (list string)) "malformed submitted evidence projects empty"
      [] (member "submitted_evidence" row |> Yojson.Safe.Util.to_list
          |> List.map Yojson.Safe.Util.to_string);
    (* The detail comes from this module's snapshot decoder, which the identity
       projection now runs, so it names the offending value rather than only
       its expected shape. *)
    Alcotest.(check string) "missing and malformed fields are distinguished"
      ("missing current-schema field \"required_artifacts\"; "
       ^ "malformed current-schema field \"submitted_evidence\": "
       ^ "submitted evidence snapshot item must be an object, got "
       ^ "\"trace://must-not-be-partially-projected\"")
      (member "evidence_projection_error" row |> Yojson.Safe.Util.to_string))

(* Both consumers must reject the whole saved snapshot and keep the first
   canonical item error. Replacing that item exposes the next error on the
   same request, including through the dashboard's cached listing. *)
let test_persisted_snapshot_errors_agree_across_consumers () =
  let module Store = Workspace_verification_store in
  with_temp_base_path (fun base_path ->
    let request_id = "vrf-snapshot-first-error" in
    let task_id = "task-snapshot-first-error" in
    let worker = "keeper-alpha" in
    let valid_artifact = evidence_snapshot_item "artifact:leading.txt" in
    let artifact_without_bytes =
      `Assoc [
        ("kind", `String "artifact");
        ("reference", `String "artifact:missing-bytes.txt");
        ("content", `String "captured body");
      ]
    in
    let save note =
      let output =
        `Assoc [
          ("required_artifacts", `List []);
          ("submitted_evidence",
           `List [valid_artifact; note; artifact_without_bytes]);
        ]
      in
      match V.create_request ~base_path ~task_id ~output ~criteria:[]
              ~worker ~request_id () with
      | Ok _ -> ()
      | Error detail -> Alcotest.fail ("create_request failed: " ^ detail)
    in
    let check_consumers expected_detail =
      (match Store.inspect_submitted_evidence_for_authority
         ~base_path ~request_id ~task_id ~task_worker:worker
         ~authority:(Masc_domain.Human_operator { operator_id = "test-operator" }) with
       | Store.Evidence_unavailable
           { request_id = actual_id; reason = Store.Evidence_snapshot_invalid detail } ->
         Alcotest.(check string) "authority reports the saved request" request_id actual_id;
         Alcotest.(check string) "authority keeps the first canonical item error"
           expected_detail detail
       | Store.Evidence_unavailable { reason; _ } ->
         Alcotest.fail (Store.evidence_access_failure_to_string ~request_id reason)
       | Store.Evidence_available _ ->
         Alcotest.fail "authority exposed a partial malformed snapshot");
      let row =
        match member "requests" (D.requests_json ~base_path ()) with
        | `List [row] -> row
        | _ -> Alcotest.fail "expected one saved request in the dashboard"
      in
      Alcotest.(check string) "dashboard reports the same request" request_id
        (member "request_id" row |> Yojson.Safe.Util.to_string);
      Alcotest.(check (list string)) "valid required artifacts stay empty" []
        (member "required_artifacts" row |> Yojson.Safe.Util.to_list
         |> List.map Yojson.Safe.Util.to_string);
      Alcotest.(check (list string)) "dashboard exposes no valid prefix" []
        (member "submitted_evidence" row |> Yojson.Safe.Util.to_list
         |> List.map Yojson.Safe.Util.to_string);
      Alcotest.(check string) "dashboard wraps the same canonical item error"
        ("malformed current-schema field \"submitted_evidence\": " ^ expected_detail)
        (member "evidence_projection_error" row |> Yojson.Safe.Util.to_string)
    in
    save (`Assoc [("kind", `String "note"); ("content", `Int 7)]);
    check_consumers "submitted evidence snapshot field content must be a string, got 7";
    save (`Assoc [("kind", `String "note"); ("content", `String "repaired note")]);
    check_consumers "submitted evidence snapshot is missing bytes")

(* The live store holds 47 artifact, 231 note and 6 unreadable items written by
   the current serializer. Each kind must reach the operator as an identity
   line; an unreadable item must name its failure instead of vanishing. *)
let test_requests_json_projects_every_snapshot_item_kind () =
  with_temp_base_path (fun base_path ->
    let output =
      `Assoc [
        ("required_artifacts", `List []);
        ("submitted_evidence", `List [
          `Assoc [
            ("kind", `String "artifact");
            ("reference", `String "artifact:repos/demo/main.ml");
            ("content", `String "let () = ()");
            ("bytes", `Int 11);
          ];
          `Assoc [
            ("kind", `String "note");
            ("content", `String "executor summary");
          ];
          `Assoc [
            ("kind", `String "artifact_unreadable");
            ("reference", `String "artifact:repos/demo/gone.ml");
            ("reason", `Assoc [("code", `String "read_error");
              ("detail", `String "cat: repo/evidence/gone.ml: No such file or directory")]);
          ];
          (* A text too large for the record is named by its content address,
             and one over the read ceiling by its size and the ceiling. *)
          `Assoc [
            ("kind", `String "artifact_body");
            ("reference", `String "artifact:repos/demo/build.log");
            ("blob", `Assoc [
              ("_blob", `Assoc [
                ("sha256",
                 `String "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef");
                ("bytes", `Int 300000);
                ("mime", `String "text/plain");
                ("preview", `String "")])]);
          ];
          `Assoc [
            ("kind", `String "artifact_unreadable");
            ("reference", `String "artifact:repos/demo/huge.log");
            ("reason", `Assoc [("code", `String "too_large"); ("cap", `Int 67108864);
              ("at_least", `Int 70000000)]);
          ];
        ]);
      ]
    in
    let _req =
      match V.create_request ~base_path ~task_id:"task-snapshot-kinds"
              ~output ~criteria:[] ~worker:"keeper-alpha" () with
      | Ok req -> req
      | Error e -> Alcotest.fail (Printf.sprintf "create_request failed: %s" e)
    in
    let row =
      match member "requests" (D.requests_json ~base_path ()) with
      | `List [row] -> row
      | _ -> Alcotest.fail "expected one snapshot request"
    in
    Alcotest.(check (option string)) "snapshot projects without error"
      None
      (match member "evidence_projection_error" row with
       | `String s -> Some s
       | _ -> None);
    Alcotest.(check (list string)) "every item kind reaches the operator"
      [ "artifact:repos/demo/main.ml"
      ; "note:executor summary"
      ; "artifact:repos/demo/gone.ml (unreadable: read_error: cat: repo/evidence/gone.ml: No such file or directory)"
      ; "artifact:repos/demo/build.log (stored whole: 0123456789ab)"
      ; "artifact:repos/demo/huge.log (unreadable: too_large: at least 70000000 bytes, ceiling 67108864)"
      ]
      (member "submitted_evidence" row |> Yojson.Safe.Util.to_list
       |> List.map Yojson.Safe.Util.to_string))

(* ── Verification_summary ───────────────────────────── *)

let read_summary ~base_path =
  match S.read ~base_path with
  | Ok summary -> summary
  | Error detail -> Alcotest.fail ("summary read failed: " ^ detail)

let int_field name j =
  match member name j with
  | `Int n -> n
  | _ -> Alcotest.fail (Printf.sprintf "%s not int" name)

let string_field name j =
  match member name j with
  | `String value -> value
  | _ -> Alcotest.fail (Printf.sprintf "%s not string" name)

(* A stored file the schema cannot read must not take the projection with it.

   This is the shape that reached production: a producer removed on 2026-08-07
   left 171 records whose [criteria] entries are objects rather than strings,
   and the projection raised on the first of them, so the dashboard read
   answered 500 for five days while 122 readable records sat beside them. The
   fixture writes that exact shape rather than truncated JSON, so the case
   fails if the projection ever goes back to reading the store all-or-nothing. *)
let superseded_criteria_record =
  {|{"id":"vrf-superseded","task_id":"t-superseded","output":null,|}
  ^ {|"criteria":[{"type":"custom","description":"Task scope satisfied"}],|}
  ^ {|"worker":"w","created_at":1.0}|}

let test_projection_survives_an_unreadable_record () =
  with_temp_base_path (fun base_path ->
    let readable =
      create_pending_request ~base_path ~task_id:"t-readable" ~worker:"w"
        ~criteria:[ "criterion" ] ~evidence:[]
    in
    let dir = Filename.concat base_path ".masc/verifications" in
    Fs_compat.save_file
      (Filename.concat dir "vrf-superseded.json")
      superseded_criteria_record;

    let requests = D.requests_json ~base_path () in
    Alcotest.(check int)
      "the readable request is still projected"
      1
      (int_field "total" requests);
    Alcotest.(check int)
      "the unreadable record is counted, not swallowed"
      1
      (int_field "unreadable_total" requests);
    (match member "unreadable" requests with
     | `List [ entry ] ->
       Alcotest.(check bool)
         "the unreadable entry names its file"
         true
         (Astring.String.is_infix ~affix:"vrf-superseded.json"
            (string_field "path" entry));
       Alcotest.(check bool)
         "the unreadable entry carries why it could not be read"
         false
         (String.equal (String.trim (string_field "detail" entry)) "")
     | _ -> Alcotest.fail "unreadable is not a one-element list");

    (* The summary reads the same store and must agree. *)
    let summary = read_summary ~base_path in
    Alcotest.(check int) "summary counts the readable request"
      1 summary.S.total;
    Alcotest.(check int) "summary counts the unreadable record"
      1 (List.length summary.S.unreadable);
    ignore readable)

let test_requests_and_summary_remain_available_after_fd_observation () =
  with_temp_base_path (fun base_path ->
    let _ =
      create_pending_request
        ~base_path
        ~task_id:"task-fd-pressure"
        ~worker:"keeper-alpha"
        ~criteria:[ "verification remains visible under FD pressure" ]
        ~evidence:[ "ref-fd" ]
    in
    FD.reset_for_tests ();
    FD.note_exception
      ~site:"test"
      (Unix.Unix_error (Unix.EMFILE, "open", "verification fixture"));
    Fun.protect
      ~finally:FD.reset_for_tests
      (fun () ->
        let requests = D.requests_json ~base_path () in
        Alcotest.(check int) "request remains visible" 1 (int_field "total" requests);
        Alcotest.(check string)
          "requests expose observation-only mode"
          "observation_only"
          (string_field "mode" requests);
        Alcotest.(check int)
          "requests expose exact process FD observation"
          1
          (int_field "process_fd_exhaustion_observations_total" requests);
        Alcotest.(check bool)
          "requests do not synthesize degraded state"
          true
          (member "degraded" requests = `Null);
        (match member "requests" requests with
         | `List [ _ ] -> ()
         | _ -> Alcotest.fail "request should remain visible during fd pressure");
        let summary = read_summary ~base_path in
        Alcotest.(check int) "summary remains complete" 1 summary.S.total))

(* ── Queue view ─────────────────────────────────────── *)

(* Built through the decoder the store reads with, so the fixture cannot drift
   from the on-disk shape the way a hand-built record would. *)
let backlog_of_tasks tasks =
  let json =
    `Assoc
      [ ("tasks", `List tasks)
      ; ("pending_completion_rejections", `List [])
      ; ("delivered_completion_rejections", `List [])
      ; ("task_deletion_receipts", `List [])
      ; ("last_updated", `String "2026-09-16T00:00:00Z")
      ; ("version", `Int 1)
      ]
  in
  match Masc_domain.backlog_of_yojson json with
  | Ok backlog -> backlog
  | Error detail -> Alcotest.fail ("backlog fixture: " ^ detail)

let awaiting_task ~task_id ~verification_id () =
  `Assoc
    [ ("id", `String task_id)
    ; ("title", `String "fixture")
    ; ("description", `String "")
    ; ("status", `String "awaiting_verification")
    ; ("created_at", `String "2026-09-16T00:00:00Z")
    ; ("assignee", `String "keeper-alpha")
    ; ("started_at", `String "2026-09-16T00:00:00Z")
    ; ("submitted_at", `String "2026-09-16T00:00:00Z")
    ; ("verification_id", `String verification_id)
    ]

let done_task ~task_id =
  `Assoc
    [ ("id", `String task_id)
    ; ("title", `String "fixture")
    ; ("description", `String "")
    ; ("status", `String "done")
    ; ("created_at", `String "2026-09-16T00:00:00Z")
    ; ("assignee", `String "keeper-alpha")
    ; ("completed_at", `String "2026-09-16T00:00:00Z")
    ]

let request_ids j =
  match member "requests" j with
  | `List rows ->
      List.map
        (fun row ->
          match member "request_id" row with
          | `String id -> id
          | _ -> Alcotest.fail "request_id is not a string")
        rows
  | _ -> Alcotest.fail "requests is not a list"

let string_list_field name j =
  match member name j with
  | `List items ->
      List.map
        (fun item ->
          match item with
          | `String s -> s
          | _ -> Alcotest.fail (name ^ " holds a non-string"))
        items
  | _ -> Alcotest.fail (name ^ " is not a list")

(* A task waiting on a request is one that names it. *)
let waits_on request_id = { P.request_id }

let test_awaiting_tasks_read_the_id_the_task_waits_on () =
  let backlog =
    backlog_of_tasks
      [ awaiting_task ~task_id:"task-1" ~verification_id:"vrf-1" ()
      ; done_task ~task_id:"task-2"
      ; awaiting_task ~task_id:"task-3" ~verification_id:"vrf-3" ()
      ]
  in
  Alcotest.(check (list string))
    "only awaiting tasks name a request"
    [ "vrf-1"; "vrf-3" ]
    (List.map (fun (t : P.awaiting_task) -> t.P.request_id) (P.awaiting_tasks backlog))

(* The store keeps every submission, so a task re-submitted twice leaves two
   records and is waiting on one of them. Matching on task status alone drew
   both; joining on the id the task carries draws the live one. *)
let test_awaiting_view_joins_on_the_request_the_task_waits_on () =
  with_temp_base_path (fun base_path ->
    let superseded =
      create_pending_request ~base_path ~task_id:"task-dup"
        ~worker:"keeper-alpha" ~criteria:[] ~evidence:[ "ref-1" ]
    in
    let live =
      create_pending_request ~base_path ~task_id:"task-dup"
        ~worker:"keeper-alpha" ~criteria:[] ~evidence:[ "ref-2" ]
    in
    let _finished =
      create_pending_request ~base_path ~task_id:"task-finished"
        ~worker:"keeper-beta" ~criteria:[] ~evidence:[ "ref-3" ]
    in
    let view =
      P.Awaiting_operator (P.Backlog_read { live = [ waits_on live.V.id ] })
    in
    let queue = D.requests_json ~base_path ~view () in
    Alcotest.(check int) "queue holds one row" 1 (int_field "total" queue);
    Alcotest.(check (list string))
      "the row is the record the task waits on"
      [ live.V.id ]
      (request_ids queue);
    Alcotest.(check string) "view is reported back" "awaiting"
      (match member "view" queue with
       | `String s -> s
       | _ -> Alcotest.fail "view is not a string");
    Alcotest.(check int) "nothing is unaccounted for" 0
      (int_field "awaiting_unresolved_total" queue);
    let history = D.requests_json ~base_path () in
    Alcotest.(check int) "the history still holds all three" 3
      (int_field "total" history);
    Alcotest.(check bool) "the superseded record is still in the history" true
      (List.mem superseded.V.id (request_ids history)))

(* A task waiting on a record that is not in the store is a task nothing can
   move. Dropping the id would leave it stuck with no screen able to say why. *)
let test_awaiting_view_reports_an_id_with_no_record () =
  with_temp_base_path (fun base_path ->
    let live =
      create_pending_request ~base_path ~task_id:"task-live"
        ~worker:"keeper-alpha" ~criteria:[] ~evidence:[]
    in
    let view =
      P.Awaiting_operator
        (P.Backlog_read
           { live = [ waits_on live.V.id; waits_on "vrf-no-such-record" ] })
    in
    let queue = D.requests_json ~base_path ~view () in
    Alcotest.(check int) "only the resolvable id becomes a row" 1
      (int_field "total" queue);
    Alcotest.(check int) "the unresolvable id is counted" 1
      (int_field "awaiting_unresolved_total" queue);
    Alcotest.(check (list string)) "and named"
      [ "vrf-no-such-record" ]
      (string_list_field "awaiting_unresolved" queue))

(* The queue opens the files the backlog names and no other. Every other file
   in the store is one the history view cannot read, so a queue that walked
   the store would report them; the queue reports none, while the history,
   which does walk the store, reports all of them. *)
let test_the_awaiting_view_opens_only_the_files_it_names () =
  with_temp_base_path (fun base_path ->
    let live =
      create_pending_request ~base_path ~task_id:"task-live"
        ~worker:"keeper-alpha" ~criteria:[] ~evidence:[]
    in
    let dir = Filename.concat base_path ".masc/verifications" in
    let others = [ "vrf-other-1"; "vrf-other-2"; "vrf-other-3" ] in
    List.iter
      (fun id -> Fs_compat.save_file (Filename.concat dir (id ^ ".json")) "{")
      others;
    let view =
      P.Awaiting_operator (P.Backlog_read { live = [ waits_on live.V.id ] })
    in
    let queue = D.requests_json ~base_path ~view () in
    Alcotest.(check (list string)) "the queue is the named request"
      [ live.V.id ] (request_ids queue);
    Alcotest.(check int) "no file outside the queue was opened" 0
      (int_field "unreadable_total" queue);
    let history = D.requests_json ~base_path () in
    Alcotest.(check int) "the history walks the store and finds them"
      (List.length others) (int_field "unreadable_total" history))

(* A task waiting on a record whose file is there but cannot be read waits on
   a record, not on nothing: the file is reported unreadable with its path,
   and the id is not counted as unresolved. *)
let test_an_awaited_file_that_cannot_be_read_is_unreadable_not_unresolved () =
  with_temp_base_path (fun base_path ->
    let dir = Filename.concat base_path ".masc/verifications" in
    Fs_compat.mkdir_p dir;
    Fs_compat.save_file (Filename.concat dir "vrf-broken.json") "{";
    let view =
      P.Awaiting_operator (P.Backlog_read { live = [ waits_on "vrf-broken" ] })
    in
    let queue = D.requests_json ~base_path ~view () in
    Alcotest.(check int) "no row" 0 (int_field "total" queue);
    Alcotest.(check int) "the file is unreadable" 1
      (int_field "unreadable_total" queue);
    Alcotest.(check int) "the id is not unresolved" 0
      (int_field "awaiting_unresolved_total" queue);
    match member "unreadable" queue with
    | `List [ entry ] ->
      Alcotest.(check bool) "the entry names the file" true
        (Astring.String.is_infix ~affix:"vrf-broken.json"
           (string_field "path" entry))
    | _ -> Alcotest.fail "unreadable is not a one-element list")

(* A backlog id names one file in the request directory. An id that is a path
   would name another file, so it is reported and nothing is opened. *)
let test_an_awaited_id_that_is_a_path_is_not_opened () =
  with_temp_base_path (fun base_path ->
    let outside = Filename.concat base_path ".masc/outside.json" in
    (* The request directory exists, so without the guard
       [<dir>/../outside.json] would resolve to this file and be opened. *)
    Fs_compat.mkdir_p (Filename.concat base_path ".masc/verifications");
    Fs_compat.save_file outside "{}";
    let view =
      P.Awaiting_operator
        (P.Backlog_read { live = [ waits_on "../outside" ] })
    in
    let queue = D.requests_json ~base_path ~view () in
    Alcotest.(check int) "no row" 0 (int_field "total" queue);
    Alcotest.(check int) "the id is reported" 1
      (int_field "unreadable_total" queue);
    match member "unreadable" queue with
    | `List [ entry ] ->
      Alcotest.(check bool) "the reason says it is not a file name" true
        (Astring.String.is_infix ~affix:"is not a file name"
           (string_field "detail" entry))
    | _ -> Alcotest.fail "unreadable is not a one-element list")

(* The queue's cost follows the ids it asks for, not the size of the store. A
   fresh listing projects a request each time it opens and parses its file, so
   the projection count is the number of files read: the lookup reads the two
   named files, and growing the rest of the store from 3 to 9 requests does not
   make it read more. The full walk, read the same way, reads every file. *)
let test_a_lookup_by_id_reads_only_the_named_files_however_large_the_store () =
  with_temp_base_path (fun base_path ->
    let make n =
      List.init n (fun _ ->
        create_pending_request ~base_path ~task_id:"task-history"
          ~worker:"keeper-alpha" ~criteria:[] ~evidence:[])
    in
    let ids = List.map (fun (r : V.verification_request) -> r.V.id) (make 2) in
    let counting_listing () =
      let opened = ref 0 in
      let listing =
        V.listing
          ~project:(fun (r : V.verification_request) ->
            incr opened;
            Ok r.V.id)
          ()
      in
      (listing, opened)
    in
    let files_read_by_lookup () =
      let listing, opened = counting_listing () in
      let found = V.list_projected_ids listing base_path ids in
      Alcotest.(check (list string)) "the named requests, in the order asked"
        ids found.V.named.V.readable;
      !opened
    in
    ignore (make 3);
    let with_three_others = files_read_by_lookup () in
    ignore (make 6);
    let with_nine_others = files_read_by_lookup () in
    Alcotest.(check int) "only the named files are read" 2 with_three_others;
    Alcotest.(check int) "a larger store costs the lookup nothing more"
      with_three_others with_nine_others;
    let listing, opened = counting_listing () in
    (match V.list_projected listing base_path with
     | Ok _ -> ()
     | Error detail -> Alcotest.fail detail);
    Alcotest.(check int) "the full walk reads every file" 11 !opened)

(* Every reader joins on the id a file is named by, so a file named for one
   request that holds another is unreadable to the lookup and to the walk
   alike, rather than standing in for the request its name promises. *)
let test_a_file_holding_another_id_is_unreadable () =
  with_temp_base_path (fun base_path ->
    let held =
      create_pending_request ~base_path ~task_id:"task-held"
        ~worker:"keeper-alpha" ~criteria:[] ~evidence:[]
    in
    let dir = Filename.concat base_path ".masc/verifications" in
    Fs_compat.save_file
      (Filename.concat dir "vrf-misnamed.json")
      (Fs_compat.load_file (Filename.concat dir (held.V.id ^ ".json")));
    let listing = V.listing ~project:(fun (r : V.verification_request) -> Ok r.V.id) () in
    let found = V.list_projected_ids listing base_path [ "vrf-misnamed" ] in
    Alcotest.(check (list string)) "the lookup keeps nothing" [] found.V.named.V.readable;
    Alcotest.(check (list string)) "and calls it unreadable, not absent" []
      found.V.absent;
    (match found.V.named.V.unreadable with
     | [ entry ] ->
       Alcotest.(check bool) "the reason names the id it holds" true
         (Astring.String.is_infix ~affix:held.V.id entry.V.unreadable_detail)
     | _ -> Alcotest.fail "expected one unreadable entry");
    match V.list_projected listing base_path with
    | Error detail -> Alcotest.fail detail
    | Ok scan ->
      Alcotest.(check (list string)) "the walk keeps the request under its own name"
        [ held.V.id ] scan.V.readable;
      Alcotest.(check int) "and reports the misnamed file" 1
        (List.length scan.V.unreadable))

(* A store whose directory is a file is broken, not empty: an id looked up
   under it is unreadable with the reason, not reported as a missing record. *)
let test_a_lookup_under_a_store_that_is_a_file_is_unreadable () =
  with_temp_base_path (fun base_path ->
    let masc = Filename.concat base_path ".masc" in
    Fs_compat.mkdir_p masc;
    Fs_compat.save_file (Filename.concat masc "verifications") "not a directory";
    let listing = V.listing ~project:(fun (r : V.verification_request) -> Ok r.V.id) () in
    let found = V.list_projected_ids listing base_path [ "vrf-any" ] in
    Alcotest.(check (list string)) "not absent" [] found.V.absent;
    Alcotest.(check int) "unreadable" 1 (List.length found.V.named.V.unreadable))

(* An unreadable backlog is not an empty queue. Answering with the unfiltered
   store would report every request ever submitted as work. *)
let test_awaiting_view_without_a_readable_backlog_carries_the_reason () =
  with_temp_base_path (fun base_path ->
    let _ =
      create_pending_request ~base_path ~task_id:"task-live"
        ~worker:"keeper-alpha" ~criteria:[] ~evidence:[]
    in
    let view = P.Awaiting_operator (P.Backlog_unreadable "backlog.json: bad json") in
    let queue = D.requests_json ~base_path ~view () in
    Alcotest.(check int) "no queue without a join" 0 (int_field "total" queue);
    Alcotest.(check (list string)) "and no rows" [] (request_ids queue);
    Alcotest.(check string) "the reason travels with the empty queue"
      "backlog.json: bad json"
      (match member "backlog_error" queue with
       | `String s -> s
       | _ -> Alcotest.fail "backlog_error is not a string"))

(* A listing keeps each request's row for the version of its file, so a file
   unchanged since the last listing is not read again: with its bytes made
   unreadable to this process, the row still comes back and nothing is
   reported unreadable. Writing the request replaces the file, and the next
   listing reads the new one. *)
let test_an_unchanged_request_file_is_not_read_again () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_temp_base_path (fun base_path ->
    let titled title =
      `Assoc
        [ ("required_artifacts", `List [])
        ; ("submitted_evidence", `List [])
        ; ("task_title", `String title)
        ]
    in
    let create title =
      match
        V.create_request ~base_path ~task_id:"task-kept" ~output:(titled title)
          ~criteria:[ "kept" ] ~worker:"keeper-alpha"
          ~request_id:"vrf-kept" ()
      with
      | Ok req -> req
      | Error e -> Alcotest.fail (Printf.sprintf "create_request failed: %s" e)
    in
    let listing () =
      let j = D.requests_json ~base_path () in
      let titles =
        match member "requests" j with
        | `List rows -> List.map (string_field "task_title") rows
        | _ -> Alcotest.fail "requests is not a list"
      in
      titles, int_field "unreadable_total" j
    in
    let req = create "first" in
    Alcotest.(check (pair (list string) int)) "the first listing reads the file"
      ([ "first" ], 0) (listing ());
    let path = Workspace_verification_store.request_path base_path req.V.id in
    Unix.chmod path 0o000;
    Fun.protect ~finally:(fun () -> Unix.chmod path 0o600) (fun () ->
      Alcotest.(check (pair (list string) int))
        "an unchanged file is neither read again nor reported unreadable"
        ([ "first" ], 0) (listing ()));
    ignore (create "second" : V.verification_request);
    Alcotest.(check (pair (list string) int)) "a written file is read again"
      ([ "second" ], 0) (listing ()))

(* A row is built for every readable request, not only those on a page, so a
   request whose row cannot be built -- a creation time [Unix.gmtime] cannot
   represent -- is reported unreadable with the reason, and the listing and
   the summary still answer for the requests beside it. *)
let test_a_request_whose_row_cannot_be_built_is_reported_unreadable () =
  with_temp_base_path (fun base_path ->
    let shown =
      create_pending_request ~base_path ~task_id:"task-shown" ~worker:"keeper-alpha"
        ~criteria:[ "shown" ] ~evidence:[]
    in
    let far =
      { shown with V.id = "vrf-far"; V.task_id = "task-far"; V.created_at = 1e18 }
    in
    Yojson.Safe.to_file
      (Workspace_verification_store.request_path base_path far.V.id)
      (V.request_to_yojson far);
    let listing = D.requests_json ~base_path () in
    Alcotest.(check (list string)) "the request beside it still lists"
      [ shown.V.id ] (request_ids listing);
    Alcotest.(check int) "the one without a row is unreadable" 1
      (int_field "unreadable_total" listing);
    Alcotest.(check int) "the summary still counts the other" 1
      (read_summary ~base_path).S.total;
    Alcotest.(check int) "and agrees that one is unreadable" 1
      (List.length (read_summary ~base_path).S.unreadable))

(* The next cases change a request's bytes while keeping or replacing the
   version the listing keeps rows under (device, inode, size, modification
   time). A whole-second mtime is restored exactly by [Unix.utimes]. *)
let fixed_mtime = 1_700_000_000.0

let titled_output title =
  `Assoc
    [ ("required_artifacts", `List [])
    ; ("submitted_evidence", `List [])
    ; ("task_title", `String title)
    ]

let create_titled ~base_path ~request_id title =
  match
    V.create_request ~base_path ~task_id:"task-listed" ~output:(titled_output title)
      ~criteria:[ "listed" ] ~worker:"keeper-alpha" ~request_id ()
  with
  | Ok req -> req
  | Error e -> Alcotest.fail (Printf.sprintf "create_request failed: %s" e)

let listed_titles ~base_path =
  match member "requests" (D.requests_json ~base_path ()) with
  | `List rows -> List.map (string_field "task_title") rows
  | _ -> Alcotest.fail "requests is not a list"

let file_version path =
  let st = Unix.stat path in
  Printf.sprintf "dev=%d ino=%d size=%d mtime=%.9f" st.Unix.st_dev st.Unix.st_ino
    st.Unix.st_size st.Unix.st_mtime

let replace_once text ~from ~into =
  let text_length = String.length text and from_length = String.length from in
  let rec find at =
    if at + from_length > text_length then Alcotest.fail (Printf.sprintf "%S not found" from)
    else if String.equal (String.sub text at from_length) from then at
    else find (at + 1)
  in
  let at = find 0 in
  String.sub text 0 at ^ into ^ String.sub text (at + from_length) (text_length - at - from_length)

(* Same inode, same length, the fixed mtime again: the version stays what it
   was while the bytes change. *)
let rewrite_in_place path ~from ~into =
  if String.length from <> String.length into then
    Alcotest.fail "an in-place rewrite must keep the length";
  let next = replace_once (In_channel.with_open_bin path In_channel.input_all) ~from ~into in
  let fd = Unix.openfile path [ Unix.O_WRONLY ] 0 in
  Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
    let rec write off =
      if off < String.length next then
        write (off + Unix.write_substring fd next off (String.length next - off))
    in
    write 0);
  Unix.utimes path fixed_mtime fixed_mtime

(* A writer that cannot reach this process's listings -- another masc
   process, an operator -- replaces a request file. The new file's version is
   what makes the next listing read it. *)
let test_a_replaced_request_file_is_read_again () =
  with_temp_base_path (fun base_path ->
    let req = create_titled ~base_path ~request_id:"vrf-replaced" "first" in
    Alcotest.(check (list string)) "the first listing" [ "first" ]
      (listed_titles ~base_path);
    let path = Workspace_verification_store.request_path base_path req.V.id in
    let replacement = path ^ ".replacement" in
    Out_channel.with_open_bin replacement (fun oc ->
      output_string oc
        (replace_once (In_channel.with_open_bin path In_channel.input_all)
           ~from:"\"first\"" ~into:"\"other\""));
    Unix.rename replacement path;
    Alcotest.(check (list string)) "the replaced file is read again" [ "other" ]
      (listed_titles ~base_path))

(* Writing a request drops its row from every listing. The path is then put
   back on the file the listing kept, rewritten in place with its version
   restored, which the version alone cannot tell apart; the next listing
   still reads it. *)
let test_writing_a_request_drops_its_kept_row () =
  with_temp_base_path (fun base_path ->
    let req = create_titled ~base_path ~request_id:"vrf-written" "first" in
    let path = Workspace_verification_store.request_path base_path req.V.id in
    Unix.utimes path fixed_mtime fixed_mtime;
    let kept = file_version path in
    Alcotest.(check (list string)) "the first listing" [ "first" ]
      (listed_titles ~base_path);
    let held = path ^ ".held" in
    Unix.link path held;
    ignore (create_titled ~base_path ~request_id:"vrf-written" "second" : V.verification_request);
    rewrite_in_place held ~from:"\"first\"" ~into:"\"FIRST\"";
    Unix.rename held path;
    Alcotest.(check string) "the path is back on the version the listing kept" kept
      (file_version path);
    Alcotest.(check (list string)) "the listing reads the file again" [ "FIRST" ]
      (listed_titles ~base_path))

(* Deleting a request drops its row the same way. *)
let test_deleting_a_request_drops_its_kept_row () =
  with_temp_base_path (fun base_path ->
    let req = create_titled ~base_path ~request_id:"vrf-deleted" "first" in
    let path = Workspace_verification_store.request_path base_path req.V.id in
    Unix.utimes path fixed_mtime fixed_mtime;
    let kept = file_version path in
    Alcotest.(check (list string)) "the first listing" [ "first" ]
      (listed_titles ~base_path);
    let held = path ^ ".held" in
    Unix.link path held;
    (match V.delete_request base_path req.V.id with
     | Ok () -> ()
     | Error e -> Alcotest.fail e);
    rewrite_in_place held ~from:"\"first\"" ~into:"\"FIRST\"";
    Unix.rename held path;
    Alcotest.(check string) "the path is back on the version the listing kept" kept
      (file_version path);
    Alcotest.(check (list string)) "the listing reads the file again" [ "FIRST" ]
      (listed_titles ~base_path))

(* Rows come newest first by creation time, whatever order the file names
   sort in. *)
let test_requests_list_newest_first () =
  with_temp_base_path (fun base_path ->
    let created request_id created_at =
      let req = create_titled ~base_path ~request_id request_id in
      Yojson.Safe.to_file
        (Workspace_verification_store.request_path base_path request_id)
        (V.request_to_yojson { req with V.created_at })
    in
    created "vrf-a" 1_700_000_001.0;
    created "vrf-b" 1_700_000_003.0;
    created "vrf-c" 1_700_000_002.0;
    Alcotest.(check (list string)) "newest first" [ "vrf-b"; "vrf-c"; "vrf-a" ]
      (request_ids (D.requests_json ~base_path ())))

let test_offset_pages_the_history_without_overlap () =
  with_temp_base_path (fun base_path ->
    let made =
      List.init 5 (fun i ->
        create_pending_request ~base_path
          ~task_id:(Printf.sprintf "task-%d" i)
          ~worker:"keeper-alpha" ~criteria:[] ~evidence:[])
    in
    let page offset = D.requests_json ~base_path ~limit:2 ~offset () in
    let first = page 0 and second = page 2 and third = page 4 in
    Alcotest.(check int) "total counts the store, not the page" 5
      (int_field "total" first);
    Alcotest.(check int) "the page reports its own size" 2
      (int_field "returned" first);
    Alcotest.(check int) "and its offset" 2 (int_field "offset" second);
    Alcotest.(check bool) "a further page exists" true
      (member "truncated" first = `Bool true);
    Alcotest.(check bool) "the last page says so" false
      (member "truncated" third = `Bool true);
    let walked = request_ids first @ request_ids second @ request_ids third in
    Alcotest.(check int) "the pages cover the store exactly once" 5
      (List.length walked);
    Alcotest.(check int) "with no repeats" 5
      (List.length (List.sort_uniq String.compare walked));
    List.iter
      (fun (r : V.verification_request) ->
        Alcotest.(check bool)
          (Printf.sprintf "%s is on some page" r.V.id)
          true
          (List.mem r.V.id walked))
      made;
    (* Past the end is an empty page, not a wrapped one. *)
    let beyond = page 99 in
    Alcotest.(check int) "reading past the end returns nothing" 0
      (int_field "returned" beyond);
    Alcotest.(check int) "while still reporting the total" 5
      (int_field "total" beyond))

let test_requested_view_of_string_refuses_an_unknown_name () =
  Alcotest.(check bool) "awaiting" true
    (P.requested_view_of_string "awaiting" = Ok P.Ask_awaiting);
  Alcotest.(check bool) "all" true
    (P.requested_view_of_string "all" = Ok P.Ask_all);
  match P.requested_view_of_string "pending" with
  | Ok _ -> Alcotest.fail "an unknown view must not resolve to a default"
  | Error detail ->
      Alcotest.(check bool) "the refusal names the input" true
        (Astring.String.is_infix ~affix:"pending" detail)

(* The difference is "an id the backlog waits on that names no record
   anywhere". Taken against a task-filtered list it reported every other
   task's live id as missing -- the opposite of what the field says. *)
let test_a_task_filter_does_not_invent_unresolved_ids () =
  with_temp_base_path (fun base_path ->
    let mine =
      create_pending_request ~base_path ~task_id:"task-mine"
        ~worker:"keeper-alpha" ~criteria:[] ~evidence:[]
    in
    let other =
      create_pending_request ~base_path ~task_id:"task-other"
        ~worker:"keeper-beta" ~criteria:[] ~evidence:[]
    in
    let view =
      P.Awaiting_operator
        (P.Backlog_read { live = [ waits_on mine.V.id; waits_on other.V.id ] })
    in
    let queue = D.requests_json ~base_path ~task_id:"task-mine" ~view () in
    Alcotest.(check int) "one row for the task asked about" 1
      (int_field "total" queue);
    Alcotest.(check int) "the other task's live id is not missing" 0
      (int_field "awaiting_unresolved_total" queue);
    Alcotest.(check (list string)) "and is not named" []
      (string_list_field "awaiting_unresolved" queue))

(* A queue computed from a recovery snapshot is as old as that snapshot: the
   rows are real, and anything submitted after it is absent. A reader told
   nothing would act on it as though it were current. *)
let test_a_recovered_backlog_answers_with_its_provenance () =
  with_temp_base_path (fun base_path ->
    let live =
      create_pending_request ~base_path ~task_id:"task-live"
        ~worker:"keeper-alpha" ~criteria:[] ~evidence:[]
    in
    let view =
      P.Awaiting_operator
        (P.Backlog_recovered
           { live = [ waits_on live.V.id ]
           ; detail = "read from backlog.json.last-good: primary is bad json"
           })
    in
    let queue = D.requests_json ~base_path ~view () in
    Alcotest.(check int) "the rows are still rows" 1 (int_field "total" queue);
    Alcotest.(check bool) "nothing failed to read" true
      (member "backlog_error" queue = `Null);
    Alcotest.(check string) "but the answer says where it came from"
      "read from backlog.json.last-good: primary is bad json"
      (match member "backlog_recovery" queue with
       | `String detail -> detail
       | _ -> Alcotest.fail "backlog_recovery is not a string"))

(* Every arm of the queue view emits the same keys. A reader of
   [awaiting_unresolved_total] used to get a number on success and nothing at
   all in the one case the field exists to describe. *)
let test_every_queue_answer_carries_the_same_keys () =
  with_temp_base_path (fun base_path ->
    let queue_keys json =
      match json with
      | `Assoc fields ->
          List.sort String.compare
            (List.filter
               (fun key ->
                 List.mem key
                   [ "backlog_error"
                   ; "backlog_recovery"
                   ; "awaiting_unresolved_total"
                   ; "awaiting_unresolved"
                   ])
               (List.map fst fields))
      | _ -> Alcotest.fail "the projection is not an object"
    in
    let of_join join =
      queue_keys (D.requests_json ~base_path ~view:(P.Awaiting_operator join) ())
    in
    let expected =
      (* Pinned, not merely compared between the arms: three arms that all
         emitted nothing would agree with each other and answer nobody. *)
      [ "awaiting_unresolved"
      ; "awaiting_unresolved_total"
      ; "backlog_error"
      ; "backlog_recovery"
      ]
    in
    let read = of_join (P.Backlog_read { live = [] }) in
    Alcotest.(check (list string)) "the queue names all four" expected read;
    Alcotest.(check (list string)) "an unreadable backlog agrees" expected
      (of_join (P.Backlog_unreadable "backlog.json: bad json"));
    Alcotest.(check (list string)) "a recovered one agrees" expected
      (of_join
         (P.Backlog_recovered { live = []; detail = "stale" })))

(* The count is exact and the list is one page of it. Unbounded, the list rode
   every page of every response. *)
let test_the_unresolved_list_is_bounded_by_the_page () =
  with_temp_base_path (fun base_path ->
    let missing = List.init 5 (Printf.sprintf "vrf-missing-%d") in
    let view =
      P.Awaiting_operator (P.Backlog_read { live = List.map waits_on missing })
    in
    let queue = D.requests_json ~base_path ~limit:2 ~view () in
    Alcotest.(check int) "the count is all of them" 5
      (int_field "awaiting_unresolved_total" queue);
    Alcotest.(check int) "the list is one page" 2
      (List.length (string_list_field "awaiting_unresolved" queue)))

(* ── Registration ───────────────────────────────────── *)

let test_review_observation_refreshes_without_changing_the_submission () =
  with_temp_base_path (fun base_path ->
    let request=create_pending_request ~base_path ~task_id:"task-observed" ~worker:"w" ~criteria:[] ~evidence:[] in
    let registry=Masc.Verification_run_registry.global () in
    let observation () =
      let json=D.requests_json ~base_path () in
      match member "requests" json with
      | `List [row] -> member "review_observation" row
      | _ -> Alcotest.fail "request missing" in
    let state () = Yojson.Safe.Util.(member "state" (observation ()) |> to_string) in
    Alcotest.(check string) "no attempt observed" "unobserved" (state ());
    Masc.Verification_run_registry.register_running registry ~verification_id:request.id
      ~task_id:request.task_id ~producer:request.worker ~authority_kind:Masc.Verification_run_registry.System_llm_agent_kind
      ~authority_actor:"verifier_exact" ~started_at:1.;
    Alcotest.(check string) "fresh running observation" "running" (state ());
    Masc.Verification_run_registry.mark_completed registry ~verification_id:request.id
      ~outcome:(Masc.Verification_run_registry.Infrastructure_unavailable {stage=Lookup_surface;detail="workspace missing"})
      ~tools:[] ~elapsed_s:1. ();
    Alcotest.(check string) "fresh stopped observation" "unavailable" (state ());
    Alcotest.(check string) "actual reason retained" "workspace missing"
      Yojson.Safe.Util.(member "detail" (observation ()) |> to_string))

let test_summary_and_all_requests_coalesce_cache_and_invalidate_on_writes () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs @@ fun () ->
  with_temp_base_path (fun base_path ->
    ignore
      (create_pending_request ~base_path ~task_id:"task-coal-1" ~worker:"w"
         ~criteria:[ "c1" ] ~evidence:[]);
    ignore
      (create_pending_request ~base_path ~task_id:"task-coal-2" ~worker:"w"
         ~criteria:[ "c2" ] ~evidence:[]);
    let dir = Filename.concat base_path ".masc/verifications" in
    Fs_compat.save_file (Filename.concat dir "vrf-superseded.json") superseded_criteria_record;
    (* Part 1: Concurrent cold Verification_summary + All_requests coalesce on a
       2-worker read pool without saturating the 2nd worker. *)
    Eio.Switch.run (fun sw ->
      let read_pool = Domain_pool.create ~sw ~domain_count:2 (Eio.Stdenv.domain_mgr env) in
      Domain_pool_ref.clear_for_tests ();
      Domain_pool_ref.set_read read_pool;
      Fun.protect ~finally:Domain_pool_ref.clear_for_tests (fun () ->
        Executor_pool_ref.For_testing.with_read_pool (Domain_pool.executor_pool read_pool) (fun () ->
          let entered, signal_entered = Eio.Promise.create () in
          let release, signal_release = Eio.Promise.create () in
          let blocked_once = Atomic.make false in
          let scans = Atomic.make 0 in
          V.For_testing.with_scan_hook
            (fun ~base_path:path ->
               if String.equal path base_path then (
                 Atomic.incr scans;
                 if Atomic.compare_and_set blocked_once false true then (
                   Eio.Promise.resolve signal_entered ();
                   Eio.Promise.await release)))
            (fun () ->
               let summary_p =
                 Eio.Fiber.fork_promise ~sw (fun () ->
                   Pool_lane.with_read (fun () -> S.read ~base_path))
               in
               Eio.Promise.await entered;
               let page_p =
                 Eio.Fiber.fork_promise ~sw (fun () ->
                   Pool_lane.with_read (fun () ->
                     P.read_page ~base_path ~view:P.All_requests ()))
               in
               let summary2_p =
                 Eio.Fiber.fork_promise ~sw (fun () ->
                   Pool_lane.with_read (fun () -> S.read ~base_path))
               in
               Eio.Fiber.yield ();
               (match
                  Eio.Time.with_timeout (Eio.Stdenv.clock env) 5.0 (fun () ->
                    Ok
                      (Pool_lane.with_read (fun () ->
                         Domain_pool_ref.submit_cpu_or_inline ~name:"unrelated_read"
                           (fun () -> (Domain.self () :> int)))))
                with
                | Ok _ -> ()
                | Error `Timeout ->
                  Eio.Promise.resolve signal_release ();
                  Alcotest.fail "concurrent verification scans saturated both read-pool workers");
               Eio.Promise.resolve signal_release ();
               let summary1 =
                 match Eio.Promise.await_exn summary_p with
                 | Ok s -> s
                 | Error detail -> Alcotest.fail detail
               in
               let page =
                 match Eio.Promise.await_exn page_p with
                 | Ok p -> p
                 | Error detail -> Alcotest.fail detail
               in
               let summary2 =
                 match Eio.Promise.await_exn summary2_p with
                 | Ok s -> s
                 | Error detail -> Alcotest.fail detail
               in
               Alcotest.(check int)
                 "two trailing readers share one trailing walk instead of scanning separately"
                 2 (Atomic.get scans);
               Alcotest.(check int) "summary1 total" 2 summary1.S.total;
               Alcotest.(check int) "summary1 unreadable" 1 (List.length summary1.S.unreadable);
               Alcotest.(check int) "page total" 2 page.P.total;
               Alcotest.(check int) "page unreadable" 1 (List.length page.P.unreadable);
               Alcotest.(check int) "summary2 total" 2 summary2.S.total))));
    (* Part 2: Queued summary + All_requests on a fresh workspace share literally
       one directory walk. *)
    with_temp_base_path (fun queued_base ->
      ignore
        (create_pending_request ~base_path:queued_base ~task_id:"task-queued"
           ~worker:"w" ~criteria:[ "q" ] ~evidence:[]);
      Eio.Switch.run (fun sw ->
        let read_pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
        Domain_pool_ref.clear_for_tests ();
        Domain_pool_ref.set_read read_pool;
        Fun.protect ~finally:Domain_pool_ref.clear_for_tests (fun () ->
          Executor_pool_ref.For_testing.with_read_pool (Domain_pool.executor_pool read_pool) (fun () ->
            let occupied, signal_occupied = Eio.Promise.create () in
            let release, signal_release = Eio.Promise.create () in
            let blocker =
              Eio.Executor_pool.submit_fork ~sw (Domain_pool.executor_pool read_pool) ~weight:1.0
                (fun () ->
                  Eio.Promise.resolve signal_occupied ();
                  Eio.Promise.await release)
            in
            Eio.Promise.await occupied;
            let queued_scans = Atomic.make 0 in
            V.For_testing.with_scan_hook
              (fun ~base_path:path ->
                 if String.equal path queued_base then Atomic.incr queued_scans)
              (fun () ->
                 let s_p =
                   Eio.Fiber.fork_promise ~sw (fun () ->
                     Pool_lane.with_read (fun () -> S.read ~base_path:queued_base))
                 in
                 let p_p =
                   Eio.Fiber.fork_promise ~sw (fun () ->
                     Pool_lane.with_read (fun () ->
                       P.read_page ~base_path:queued_base ~view:P.All_requests ()))
                 in
                 Eio.Fiber.yield ();
                 Eio.Promise.resolve signal_release ();
                 ignore (Eio.Promise.await_exn blocker);
                 let s =
                   match Eio.Promise.await_exn s_p with
                   | Ok s -> s
                   | Error detail -> Alcotest.fail detail
                 in
                 let p =
                   match Eio.Promise.await_exn p_p with
                   | Ok p -> p
                   | Error detail -> Alcotest.fail detail
                 in
                 Alcotest.(check int)
                   "queued Verification_summary and All_requests share exactly one walk"
                   1 (Atomic.get queued_scans);
                 Alcotest.(check int) "queued summary count" 1 s.S.total;
                 Alcotest.(check int) "queued page count" 1 p.P.total)))));
    (* Part 3: Settled directory snapshot skips redundant walks, while review
       verdicts, create_request, and delete_request reflect immediately.
       Isolated in its own workspace so it does not depend on Part 2 bumping
       [write_generation]. *)
    with_temp_base_path (fun settled_base ->
      let req1 =
        create_pending_request ~base_path:settled_base ~task_id:"task-settled-1"
          ~worker:"w" ~criteria:[ "c1" ] ~evidence:[]
      in
      ignore
        (create_pending_request ~base_path:settled_base ~task_id:"task-settled-2"
           ~worker:"w" ~criteria:[ "c2" ] ~evidence:[]);
      let settled_dir = Filename.concat settled_base ".masc/verifications" in
      Fs_compat.save_file
        (Filename.concat settled_dir "vrf-superseded.json")
        superseded_criteria_record;
      let settled_scans = Atomic.make 0 in
      V.For_testing.with_dir_settle_s (-60.0) (fun () ->
        V.For_testing.with_scan_hook
          (fun ~base_path:path ->
             if String.equal path settled_base then Atomic.incr settled_scans)
          (fun () ->
             ignore (read_summary ~base_path:settled_base);
             let after_warm = Atomic.get settled_scans in
             Alcotest.(check int) "initial refresh ran one walk" 1 after_warm;
             for _ = 1 to 5 do
               let s = read_summary ~base_path:settled_base in
               Alcotest.(check int) "cached summary total" 2 s.S.total;
               Alcotest.(check int) "cached summary unreadable" 1 (List.length s.S.unreadable);
               match P.read_page ~base_path:settled_base ~view:P.All_requests () with
               | Ok p ->
                 Alcotest.(check int) "cached page total" 2 p.P.total;
                 Alcotest.(check int) "cached page unreadable" 1 (List.length p.P.unreadable)
               | Error detail -> Alcotest.fail detail
             done;
             Alcotest.(check int)
               "settled directory snapshot performs zero redundant walks"
               after_warm (Atomic.get settled_scans);
             let registry = Masc.Verification_run_registry.global () in
             Masc.Verification_run_registry.register_running registry
               ~verification_id:req1.V.id ~task_id:req1.V.task_id
               ~producer:req1.V.worker
               ~authority_kind:Masc.Verification_run_registry.System_llm_agent_kind
               ~authority_actor:"verifier_exact" ~started_at:1.0;
             Masc.Verification_run_registry.mark_completed registry
               ~verification_id:req1.V.id
               ~outcome:(Masc.Verification_run_registry.Approved { reason = "fresh verdict" })
               ~tools:[] ~elapsed_s:0.5 ();
             let page_with_verdict =
               match P.read_page ~base_path:settled_base ~view:P.All_requests () with
               | Ok p -> p
               | Error detail -> Alcotest.fail detail
             in
             let req1_obs =
               List.find
                 (fun (o : P.observed) -> String.equal o.P.request.P.request_id req1.V.id)
                 page_with_verdict.P.requests
             in
             Alcotest.(check string) "fresh verdict reflects without stale cache"
               "approved" (P.review_state_to_string req1_obs.P.review.P.state);
             Alcotest.(check int) "verdict join needed zero extra directory walks"
               after_warm (Atomic.get settled_scans);
             let req3 =
               create_pending_request ~base_path:settled_base ~task_id:"task-settled-3"
                 ~worker:"w" ~criteria:[ "c3" ] ~evidence:[]
             in
             Alcotest.(check int) "create_request invalidates snapshot immediately"
               3 (read_summary ~base_path:settled_base).S.total;
             (match P.read_page ~base_path:settled_base ~view:P.All_requests () with
              | Ok p -> Alcotest.(check int) "All_requests sees created request immediately" 3 p.P.total
              | Error detail -> Alcotest.fail detail);
             (match V.delete_request settled_base req3.V.id with
              | Ok () -> ()
              | Error detail -> Alcotest.fail detail);
             Alcotest.(check int) "delete_request invalidates snapshot immediately"
               2 (read_summary ~base_path:settled_base).S.total;
             match P.read_page ~base_path:settled_base ~view:P.All_requests () with
             | Ok p -> Alcotest.(check int) "All_requests sees deleted request immediately" 2 p.P.total
             | Error detail -> Alcotest.fail detail)));
    (* Part 4: A slow scan that starts inside the settle window must NOT be
       marked settled just because wall time crossed [dir_settle_s] before the
       scan finished. *)
    with_temp_base_path (fun slow_base ->
      ignore
        (create_pending_request ~base_path:slow_base ~task_id:"task-slow-1"
           ~worker:"w" ~criteria:[ "s" ] ~evidence:[]);
      let slow_dir = Filename.concat slow_base ".masc/verifications" in
      let stats = Unix.stat slow_dir in
      let initial_age =
        Float.max 0.0
          (Unix.gettimeofday () -. Float.min stats.Unix.st_mtime stats.Unix.st_ctime)
      in
      let settle_s = initial_age +. 0.25 in
      let slow_scans = Atomic.make 0 in
      let slept_once = Atomic.make false in
      V.For_testing.with_dir_settle_s settle_s (fun () ->
        V.For_testing.with_scan_hook
          (fun ~base_path:path ->
             if String.equal path slow_base then (
               Atomic.incr slow_scans;
               if Atomic.compare_and_set slept_once false true then
                 Eio.Time.sleep (Eio.Stdenv.clock env) 0.35))
          (fun () ->
             ignore (read_summary ~base_path:slow_base);
             ignore (read_summary ~base_path:slow_base);
             Alcotest.(check int)
               "slow scan started before settle_s is not falsely cached as settled"
               2 (Atomic.get slow_scans);
             ignore (read_summary ~base_path:slow_base);
             Alcotest.(check int)
               "second scan started after settle_s caches cleanly"
               2 (Atomic.get slow_scans)))))

let test_task_id_index_and_empty_id_lookup () =
  with_temp_base_path (fun base_path ->
    let req_a1 =
      create_pending_request ~base_path ~task_id:"task-idx-a"
        ~worker:"w" ~criteria:[ "a1" ] ~evidence:[]
    in
    let req_b =
      create_pending_request ~base_path ~task_id:"task-idx-b"
        ~worker:"w" ~criteria:[ "b1" ] ~evidence:[]
    in
    let req_a2 =
      create_pending_request ~base_path ~task_id:"task-idx-a"
        ~worker:"w" ~criteria:[ "a2" ] ~evidence:[]
    in
    let save_at (req : V.verification_request) created_at =
      Yojson.Safe.to_file
        (Workspace_verification_store.request_path base_path req.V.id)
        (V.request_to_yojson { req with V.created_at })
    in
    save_at req_a1 1_700_000_010.0;
    save_at req_b 1_700_000_020.0;
    save_at req_a2 1_700_000_030.0;
    let read ?task_id () =
      match P.read_page ~base_path ?task_id ~view:P.All_requests () with
      | Ok page -> page
      | Error detail -> Alcotest.fail detail
    in
    let all = read () in
    Alcotest.(check int) "all total" 3 all.P.total;
    let only_a = read ~task_id:"task-idx-a" () in
    Alcotest.(check int) "task-a total" 2 only_a.P.total;
    Alcotest.(check (list string)) "task-a newest first"
      [ req_a2.V.id; req_a1.V.id ]
      (List.map (fun (o : P.observed) -> o.P.request.P.request_id) only_a.P.requests);
    let only_b = read ~task_id:"task-idx-b" () in
    Alcotest.(check int) "task-b total" 1 only_b.P.total;
    Alcotest.(check (list string)) "task-b single id"
      [ req_b.V.id ]
      (List.map (fun (o : P.observed) -> o.P.request.P.request_id) only_b.P.requests);
    let absent = read ~task_id:"task-idx-missing" () in
    Alcotest.(check int) "missing task total" 0 absent.P.total;
    let listing = V.listing ~project:(fun (r : V.verification_request) -> Ok r.V.id) () in
    let empty_lookup = V.list_projected_ids listing base_path [] in
    Alcotest.(check int) "empty lookup readable" 0 (List.length empty_lookup.V.named.V.readable);
    Alcotest.(check int) "empty lookup absent" 0 (List.length empty_lookup.V.absent))

let () =
  Alcotest.run "dashboard_verification" [
    "requests_json", [
      Alcotest.test_case "restores boot override config inputs" `Quick
        test_config_input_override_restores_boot_override;
      Alcotest.test_case "overrides and restores env inputs" `Quick
        test_temp_base_path_overrides_and_restores_env_inputs;
      Alcotest.test_case "shape" `Quick test_requests_json_shape;
      Alcotest.test_case "uses explicit base_path, not env" `Quick
        test_requests_json_uses_explicit_base_path_not_env;
      Alcotest.test_case "task_id filter" `Quick test_task_id_filter;
      Alcotest.test_case "the task title, and nothing that is not produced" `Quick
        test_requests_json_carries_the_task_title;
      Alcotest.test_case "evidence projection errors" `Quick
        test_requests_json_surfaces_evidence_projection_error;
      Alcotest.test_case "persisted first error agrees across consumers" `Quick
        test_persisted_snapshot_errors_agree_across_consumers;
      Alcotest.test_case "projects every snapshot item kind" `Quick
        test_requests_json_projects_every_snapshot_item_kind;
      Alcotest.test_case "snapshot projection edges" `Quick
        test_requests_json_snapshot_projection_edges;
      Alcotest.test_case "fd pressure remains observation-only" `Quick
        test_requests_and_summary_remain_available_after_fd_observation;
      Alcotest.test_case "survives an unreadable record" `Quick
        test_projection_survives_an_unreadable_record;
      Alcotest.test_case "offset pages the history without overlap" `Quick
        test_offset_pages_the_history_without_overlap;
      Alcotest.test_case "an unchanged request file is not read again" `Quick
        test_an_unchanged_request_file_is_not_read_again;
      Alcotest.test_case "a replaced request file is read again" `Quick
        test_a_replaced_request_file_is_read_again;
      Alcotest.test_case "writing a request drops its kept row" `Quick
        test_writing_a_request_drops_its_kept_row;
      Alcotest.test_case "deleting a request drops its kept row" `Quick
        test_deleting_a_request_drops_its_kept_row;
      Alcotest.test_case "requests list newest first" `Quick
        test_requests_list_newest_first;
      Alcotest.test_case "a request whose row cannot be built is unreadable" `Quick
        test_a_request_whose_row_cannot_be_built_is_reported_unreadable;
      Alcotest.test_case "summary and all-requests coalesce, cache, and invalidate on writes" `Quick
        test_summary_and_all_requests_coalesce_cache_and_invalidate_on_writes;
      Alcotest.test_case "task_id index preserves order and empty id lookup short-circuits" `Quick
        test_task_id_index_and_empty_id_lookup;
    ];
    "queue_view", [
      Alcotest.test_case "attempt observations refresh separately from cached submissions" `Quick
        test_review_observation_refreshes_without_changing_the_submission;
      Alcotest.test_case "awaiting tasks name the request they wait on" `Quick
        test_awaiting_tasks_read_the_id_the_task_waits_on;
      Alcotest.test_case "the queue joins on that request, not on status" `Quick
        test_awaiting_view_joins_on_the_request_the_task_waits_on;
      Alcotest.test_case "an id with no record is reported, not dropped" `Quick
        test_awaiting_view_reports_an_id_with_no_record;
      Alcotest.test_case "an unreadable backlog is not an empty queue" `Quick
        test_awaiting_view_without_a_readable_backlog_carries_the_reason;
      Alcotest.test_case "the queue opens only the files it names" `Quick
        test_the_awaiting_view_opens_only_the_files_it_names;
      Alcotest.test_case "an awaited file that cannot be read is unreadable" `Quick
        test_an_awaited_file_that_cannot_be_read_is_unreadable_not_unresolved;
      Alcotest.test_case "an awaited id that is a path is not opened" `Quick
        test_an_awaited_id_that_is_a_path_is_not_opened;
      Alcotest.test_case "a lookup by id reads only the named files" `Quick
        test_a_lookup_by_id_reads_only_the_named_files_however_large_the_store;
      Alcotest.test_case "a file holding another id is unreadable" `Quick
        test_a_file_holding_another_id_is_unreadable;
      Alcotest.test_case "a lookup under a store that is a file is unreadable" `Quick
        test_a_lookup_under_a_store_that_is_a_file_is_unreadable;
      Alcotest.test_case "an unknown view name is refused" `Quick
        test_requested_view_of_string_refuses_an_unknown_name;
      Alcotest.test_case "a task filter does not invent unresolved ids" `Quick
        test_a_task_filter_does_not_invent_unresolved_ids;
      Alcotest.test_case "a recovered backlog says so" `Quick
        test_a_recovered_backlog_answers_with_its_provenance;
      Alcotest.test_case "every answer carries the same keys" `Quick
        test_every_queue_answer_carries_the_same_keys;
      Alcotest.test_case "the unresolved list is bounded by the page" `Quick
        test_the_unresolved_list_is_bounded_by_the_page;
    ];
  ]
