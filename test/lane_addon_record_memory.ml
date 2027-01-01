(** Real World Memory writes in an isolated workspace, followed by the
    host's record read and the worker's citation decoder. *)
open Alcotest
open Lane_addon_record_fixture

let grant = world "world_memory" []
let written result = ok (Result.map_error Masc.World_memory_db.error_to_string result)
let proposer = "writer"
let source = "keeper-local-id"
let facet = "local-facet"
let actor = "operator-recording-the-claim"

let proposal keeper_id : Masc.World_memory_types.proposal =
  { keeper_id; source_fact_ids = [source]; board_threads = [] }

let write ?(scope = "workspace") ?(provenance = Masc.World_memory_types.Proposed_by (proposal proposer))
    (config : Masc.Workspace.config) at fact_id claim =
  written (Masc.World_memory_facts.put ~base_path:config.base_path ~now:at ~actor ~fact_id ~claim
    ~category:Code_change ~facets:[facet] ~scope
    ~provenance ~lifecycle:Working)

let transition (config : Masc.Workspace.config) at fact_id to_lifecycle =
  ignore (written (Masc.World_memory_facts.transition ~base_path:config.base_path ~now:at ~actor
    ~fact_id ~to_lifecycle ~reason:"check revision visibility"))

let id (row : Material.t) =
  match row.pin with
  | Pin.World_fact { id; _ } -> id
  | _ -> fail "expected a World Memory citation"

let unavailable config start =
  match read config grant start with
  | Records.Unavailable _ -> ()
  | Page _ | Not_allowed _ -> fail "World Memory errors must leave a record read pending"

let permissions () =
  let request = binding [grant] in
  check bool "operator declaration only" true
    (Result.is_error (Records.grants ~operator_owned:false request));
  let wider = world "world_memory" ["visibilities", `List [`String "private"]] in
  check bool "the grant cannot request private scopes" true
    (Result.is_error (Records.grants ~operator_owned:true (binding [wider])))

let absent_or_broken (config : Masc.Workspace.config) =
  let path = Masc.World_memory_db.db_path ~base_path:config.base_path in
  no_changes (page config grant From_beginning);
  check bool "a read does not create the database" false (Sys.file_exists path);
  Fs_compat.save_file path "unreadable database";
  unavailable config From_beginning

let visibility config =
  let private_scope = "keeper:" ^ proposer in
  ignore (write config 1. "wf-public" "A shared change");
  ignore (write ~scope:private_scope config 2. "wf-private" "Private note");
  ignore (write config 3. "wf-hidden" "Once shared");
  ignore (write ~scope:private_scope config 4. "wf-hidden" "Now hidden");
  ignore (write ~scope:private_scope config 5. "wf-released" "Private draft");
  ignore (write config 6. "wf-released" "A change involving a private version");
  ignore (write config 7. "wf-retired" "No longer current");
  transition config 8. "wf-retired" Molted;
  let next, _, rows = page config grant From_beginning in
  let shared = only rows in
  check string "both the change and the current fact must be public" "wf-public" (id shared);
  check (option string) "no source actor" None shared.author;
  (* Extra fields on the host page could survive in retained evidence
     even if the worker does not copy them into its prompt. *)
  let fields = match read config grant From_beginning with
    | Page json -> Yojson.Safe.Util.(to_assoc (only (to_list (member "records" json))))
    | Unavailable detail | Not_allowed detail -> fail detail in
  check (list string) "the retained record has no provenance fields"
    ["author"; "body"; "id"; "kind"; "title"; "updated_at"]
    (List.sort String.compare (List.map fst fields));
  check bool "the category identifies the subject" true (Material.holds_quote shared "code_change");
  check bool "the shared claim is citable" true (Material.holds_quote shared "A shared change");
  List.iter (fun private_text ->
    check bool "no proposal, local source, facet or actor" false (Material.holds_quote shared private_text))
    [proposer; source; facet; actor];
  ignore (write config 9. "wf-released" "The next version is a fully shared change");
  let after, _, rows = page config grant next in
  check string "the next public edit is eligible" "wf-released" (id (only rows));
  no_changes (page config grant after)

let access (config : Masc.Workspace.config) =
  let module Accounts = Masc_test_rbac_fixture in
  let module Fact = Masc.World_memory_types in
  Accounts.with_fixture ~base_path:config.base_path ~operator_keepers:[proposer] @@ fun fx ->
  let personal = "kp-" ^ String.make 32 'a' in
  Accounts.create_person_keeper fx ~owner:fx.worker_user_id ~keeper_id:"private" ~engine_name:personal;
  ignore (write config 1. "wf-visible" "The operator knows this");
  ignore (write ~provenance:(Fact.Proposed_by (proposal personal))
    config 2. "wf-person" "A personal claim");
  ignore (write ~provenance:(Fact.Proposed_by_keepers [proposal personal; proposal proposer])
    config 3. "wf-joint" "A joint claim");
  let cursor, _, rows = page config grant From_beginning in
  check string "every proposer must be readable" "wf-visible" (id (only rows));
  ignore (write config 4. "wf-next" "A later change");
  Accounts.with_unreadable_zone (fun () -> unavailable config cursor);
  let _, _, rows = page config grant cursor in
  check string "retry from the same cursor after access recovers" "wf-next" (id (only rows))

let changes_and_window config =
  ignore (write config 10.25 "wf-old" "Out of range");
  ignore (write config 10.375 "wf-live" "Superseded wording");
  ignore (write config 10.5 "wf-live" "Revised claim");
  let start = Records.Since 10.5 in
  let next, _, rows = page config grant start in
  let latest = only rows in
  check string "the boundary is inclusive" "wf-live" (id latest);
  check bool "earlier wording omitted" false (Material.holds_quote latest "Superseded wording");
  check bool "current wording" true (Material.holds_quote latest "Revised claim");
  check bool "the revision is citable" true (Material.holds_quote latest "revision: 2");
  (match latest.at with
   | Material.Text time -> check (option (float 0.)) "event time" (Some 10.5) (Time_codec.parse_rfc3339_opt time)
   | _ -> fail "the record must carry the RFC 3339 change time");
  no_changes (page config grant next);
  transition config 9. "wf-live" Canonical;
  let after, _, rows = page config grant next in
  let promoted = only rows in
  check bool "an earlier wall clock cannot hide the new version" true (latest.pin <> promoted.pin);
  check bool "the current lifecycle is citable" true (Material.holds_quote promoted "lifecycle: canonical");
  no_changes (page config grant after)

let resume config =
  ignore (write config 20. "wf-a" "First claim");
  ignore (write config 20. "wf-b" "Second claim");
  let part, complete, rows = page ~max_bytes:1 config grant From_beginning in
  check bool "another fact remains" false complete;
  check string "first fact" "wf-a" (id (only rows));
  (match read config tasks part with
   | Records.Not_allowed _ -> ()
   | Page _ | Unavailable _ -> fail "a Task read must not accept a World Memory cursor");
  let finish, complete, rows = page config grant part in
  check bool "all changes delivered" true complete;
  check string "resume after the tied timestamp" "wf-b" (id (only rows));
  no_changes (page config grant finish);
  transition config 21. "wf-b" Superseded;
  no_changes (page config grant part)

(* Damage or age the scratch history without changing the production
   writer. New writes still exercise the store's own retention policy. *)
let alter_history (config : Masc.Workspace.config) sql =
  let module Sqlite = Masc_sqlite3.Sqlite3 in
  let db = Sqlite.db_open (Masc.World_memory_db.db_path ~base_path:config.base_path) in
  Fun.protect ~finally:(fun () -> ignore (Sqlite.db_close db : bool)) (fun () ->
    let result = Sqlite.exec db sql in
    if not (Sqlite.Rc.is_success result) then fail (Sqlite.errmsg db))

let evidence config =
  let old = write config 30. "wf-expired" "Outside the retained log" in
  alter_history config (Printf.sprintf "UPDATE world_meta SET next_seq = %d"
    (old.updated_seq + Masc.World_memory_change_log.max_rows + 1));
  let missing = write config 31. "wf-missing" "No proof of the write" in
  alter_history config (Printf.sprintf "DELETE FROM world_change_evidence WHERE seq = %d" missing.updated_seq);
  ignore (write config 32. "wf-mismatch" "Original claim");
  alter_history config "UPDATE world_facts SET claim = 'Unwitnessed change' WHERE fact_id = 'wf-mismatch'";
  let current = write config 33. "wf-current" "Current evidence" in
  let next, _, rows = page config grant From_beginning in
  check string "only the witnessed current version" current.fact_id (id (only rows));
  alter_history config (Printf.sprintf "UPDATE world_change_evidence SET evidence = '{}' WHERE seq = %d"
    current.updated_seq);
  unavailable config next

let cases =
  let case name test =
    test_case name `Quick (workspace (fun config ->
      Masc_test_rbac_fixture.with_fixture ~base_path:config.base_path ~operator_keepers:[proposer]
        (fun _ -> test config))) in
  [ test_case "only operators can grant shared World Memory" `Quick permissions;
    case "an absent ledger differs from an unreadable ledger" absent_or_broken;
    case "the current fact and its change must both be public" visibility;
    test_case "readable Keepers and a retryable authorization error" `Quick (workspace access);
    case "window precision and later lifecycle changes" changes_and_window;
    case "resume across ties and recheck withdrawn claims" resume;
    case "claims require matching evidence in the retained log" evidence ]
