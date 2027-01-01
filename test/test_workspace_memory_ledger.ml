module Ledger = Masc.Workspace_memory_ledger
module Context = Masc.Workspace_memory_context
module Os_current = Masc.Keeper_memory_os_current
module Os_types = Masc.Keeper_memory_os_types
module Source_current = Masc.Keeper_memory_source_current

let sha claim = Agent_core_sha256.hex claim
let str value = `String value

let ordinary ?(revision = 1) claims : Os_current.t =
  let origin : Os_types.origin = { kind = Os_types.Authored; trace_id = "trace" } in
  { revision
  ; updated_at = float_of_int revision
  ; source = { kind = Os_current.Explicit_write; trace_id = "trace" }
  ; facts = List.map (fun claim -> Os_types.observed ~claim ~category:Os_types.Fact ~now:0. ~origin) claims
  ; change = { added = []; removed = []; retained = 0; invalidated = [] }
  }

let source_bound pairs : Source_current.t =
  { revision = 1
  ; updated_at = 1.
  ; trace_id = "trace"
  ; facts = List.map (fun (path, claim) : Source_current.fact ->
      { claim; first_seen = 0.; source = { path; sha256 = sha (path ^ " bytes") } }) pairs
  ; invalidations = []
  }

let keeper ?(ordinary = Context.Missing) ?(source_bound = Context.Missing)
    ?(departures = Context.Missing) keeper_id : Context.keeper =
  { keeper_id; ordinary; source_bound; departures }

let molted facts = Context.Available { Context.molted = facts; extent = Full; absorbed = [] }

let observed claim =
  Os_types.observed ~claim ~category:Os_types.Fact ~now:0. ~origin:{ kind = Os_types.Authored; trace_id = "trace" }

let ordinary_ref keeper_id claim = Ledger.Ordinary { keeper_id; claim_sha256 = sha claim }
let source_ref keeper_id path claim = Ledger.Source_bound { keeper_id; path; claim_sha256 = sha claim }

let fact_json fact disposition =
  let fact_fields = match fact with
    | Ledger.Ordinary { keeper_id; claim_sha256 } ->
      ["keeper_id", str keeper_id; "store", str "ordinary"; "claim_sha256", str claim_sha256]
    | Ledger.Source_bound { keeper_id; path; claim_sha256 } ->
      ["keeper_id", str keeper_id; "store", str "source_bound"; "path", str path;
       "claim_sha256", str claim_sha256]
  in
  `Assoc (fact_fields @ ["disposition", disposition])

let claim_member id = `Assoc ["kind", str "claim"; "claim_id", str id]
let conflict_member id = `Assoc ["kind", str "conflict"; "conflict_id", str id]
let excluded reason = `Assoc ["kind", str "excluded"; "reason", str reason]

let ledger_json ?(claims = []) ?(conflicts = []) facts =
  `Assoc
    [ "schema", str "workspace.memory.ledger.v1"
    ; "claims", `List (List.map (fun (id, claim) ->
        `Assoc ["claim_id", str id; "claim", str claim]) claims)
    ; "conflicts", `List (List.map (fun (id, description) ->
        `Assoc ["conflict_id", str id; "description", str description]) conflicts)
    ; "facts", `List (List.map (fun (fact, disposition) -> fact_json fact disposition) facts) ]

let decode json =
  match Ledger.of_json json with
  | Ok ledger -> ledger
  | Error detail -> Alcotest.fail detail

let fact_ref =
  Alcotest.testable
    (fun formatter fact -> Yojson.Safe.pp formatter (fact_json fact `Null))
    ( = )

let new_refs (result : Ledger.reconciliation) =
  List.map (fun (pending : Ledger.pending_fact) -> pending.fact) result.new_facts

let json = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal

let test_ordinary_identity_is_the_memory_id () =
  let claim = "Build runs on OCaml 5.5.1" in
  let fact =
    Os_types.observed ~claim ~category:Os_types.Fact ~now:0. ~origin:{ kind = Os_types.Authored; trace_id = "trace" }
  in
  let result = Ledger.reconcile Ledger.empty [keeper "writer" ~ordinary:(Context.Available (ordinary [claim]))] in
  match result.new_facts with
  | [ { fact = Ledger.Ordinary { claim_sha256; _ }; claim = pending_claim } ] ->
    Alcotest.(check string) "the store's memory_id hash" (Os_types.memory_id fact) ("sha256:" ^ claim_sha256);
    Alcotest.(check string) "claim text travels with the fact" claim pending_claim
  | [] | [ { fact = Ledger.Source_bound _; _ } ] | _ :: _ :: _ ->
    Alcotest.fail "expected one ordinary fact"

let test_codec_round_trip_is_canonical () =
  let input =
    ledger_json ~claims:["c2", "Tests run from the worktree root"; "c1", "PDF has ten pages"]
      ~conflicts:["x1", "Owners disagree on the page count"]
      [ source_ref "writer" "notes/b.md" "PDF has ten pages", claim_member "c1"
      ; ordinary_ref "reviewer" "PDF has twelve pages", conflict_member "x1"
      ; ordinary_ref "writer" "PDF has ten pages", claim_member "c1"
      ; ordinary_ref "tester" "Tests run from the worktree root", claim_member "c2"
      ; ordinary_ref "auditor" "Lunch is at noon", excluded "not about the workspace" ]
  in
  let ledger = decode input in
  let canonical =
    ledger_json ~claims:["c1", "PDF has ten pages"; "c2", "Tests run from the worktree root"]
      ~conflicts:["x1", "Owners disagree on the page count"]
      [ ordinary_ref "auditor" "Lunch is at noon", excluded "not about the workspace"
      ; ordinary_ref "reviewer" "PDF has twelve pages", conflict_member "x1"
      ; ordinary_ref "tester" "Tests run from the worktree root", claim_member "c2"
      ; ordinary_ref "writer" "PDF has ten pages", claim_member "c1"
      ; source_ref "writer" "notes/b.md" "PDF has ten pages", claim_member "c1" ]
  in
  let encoded = Ledger.to_json ledger in
  Alcotest.check json "every text and disposition, entries in id order, facts in keeper, store and path order"
    canonical encoded;
  Alcotest.check json "decoding the encoding changes nothing" encoded (Ledger.to_json (decode encoded))

let replace key value = function
  | `Assoc fields -> `Assoc (List.map (fun (k, v) -> if String.equal k key then k, value else k, v) fields)
  | _ -> Alcotest.fail "fixture object"

let test_codec_refuses_malformed_ledgers () =
  let writer = ordinary_ref "writer" "PDF has ten pages" in
  let valid = ledger_json ~claims:["c1", "PDF has ten pages"] [writer, claim_member "c1"] in
  ignore (decode valid);
  let refused name input =
    match Ledger.of_json input with
    | Ok _ -> Alcotest.failf "%s: accepted" name
    | Error _ -> ()
  in
  let fact = fact_json writer (claim_member "c1") in
  let with_fact fact = replace "facts" (`List [fact]) valid in
  refused "missing top-level field"
    (match valid with `Assoc fields -> `Assoc (List.remove_assoc "conflicts" fields) | _ -> `Null);
  refused "facts that are not an array" (replace "facts" (`Assoc []) valid);
  refused "unknown top-level field"
    (match valid with `Assoc fields -> `Assoc (("extra", `Null) :: fields) | _ -> `Null);
  refused "repeated field"
    (match valid with `Assoc fields -> `Assoc (("schema", str "workspace.memory.ledger.v1") :: fields) | _ -> `Null);
  refused "other schema" (replace "schema" (str "workspace.memory.ledger.v0") valid);
  refused "short hash" (with_fact (replace "claim_sha256" (str "abc") fact));
  refused "uppercase hash" (with_fact (replace "claim_sha256" (str (String.uppercase_ascii (sha "x"))) fact));
  refused "blank keeper" (with_fact (replace "keeper_id" (str " ") fact));
  refused "unknown store" (with_fact (replace "store" (str "journal") fact));
  refused "ordinary fact with a path"
    (with_fact (match fact with `Assoc fields -> `Assoc (("path", str "a.md") :: fields) | _ -> `Null));
  refused "source-bound fact without a path" (with_fact (replace "store" (str "source_bound") fact));
  (* A ledger with no claims, so the only broken rule is the disposition's. *)
  ignore (decode (ledger_json [writer, excluded "old"]));
  refused "unknown disposition kind" (ledger_json [writer, `Assoc ["kind", str "maybe"]]);
  refused "blank exclusion reason" (ledger_json [writer, excluded " "]);
  refused "blank claim text" (ledger_json ~claims:["c1", " "] [writer, claim_member "c1"]);
  refused "fact listed twice" (replace "facts" (`List [fact; fact]) valid);
  refused "claim listed twice"
    (ledger_json ~claims:["c1", "PDF has ten pages"; "c1", "again"] [writer, claim_member "c1"]);
  refused "conflict listed twice"
    (ledger_json ~conflicts:["x1", "Owners disagree"; "x1", "again"] [writer, conflict_member "x1"]);
  refused "absent claim" (ledger_json [writer, claim_member "c1"]);
  refused "absent conflict" (ledger_json [writer, conflict_member "x1"]);
  refused "claim without members" (ledger_json ~claims:["c1", "PDF has ten pages"] [writer, excluded "old"]);
  refused "conflict without members"
    (ledger_json ~conflicts:["x1", "Owners disagree"] [writer, excluded "old"])

let test_store_missing_corrupt_and_round_trip () =
  let base_path = Filename.temp_dir "workspace-ledger" "" in
  (match Ledger.load ~base_path with
   | Ok ledger -> Alcotest.check json "no ledger file is empty" (Ledger.to_json Ledger.empty) (Ledger.to_json ledger)
   | Error detail -> Alcotest.fail detail);
  let ledger =
    decode (ledger_json ~claims:["c1", "PDF has ten pages"]
              [ordinary_ref "writer" "PDF has ten pages", claim_member "c1"])
  in
  (match Ledger.save ~base_path ledger with Ok () -> () | Error detail -> Alcotest.fail detail);
  (match Ledger.load ~base_path with
   | Ok loaded -> Alcotest.check json "saved ledger reads back" (Ledger.to_json ledger) (Ledger.to_json loaded)
   | Error detail -> Alcotest.fail detail);
  let path = Filename.concat (Ledger.directory ~base_path) "ledger.json" in
  Out_channel.with_open_bin path (fun channel -> output_string channel "{broken");
  (match Ledger.load ~base_path with
   | Ok _ -> Alcotest.fail "a corrupt ledger read as a ledger"
   | Error _ -> ());
  let missing_base = Filename.concat base_path "absent" in
  (match Ledger.observe ~reads_keeper:(Fun.const true) ~base_path:missing_base with
   | Ledger.Unavailable _ -> ()
   | Ledger.Missing | Ledger.Available _ ->
     Alcotest.fail "an invalid workspace was observed as an absent or available ledger");
  (match Ledger.load ~base_path:missing_base with
   | Ok _ -> Alcotest.fail "a missing base read as a fresh workspace"
   | Error _ -> ());
  match Ledger.save ~base_path:missing_base Ledger.empty with
  | Ok () -> Alcotest.fail "save created a missing base"
  | Error _ -> Alcotest.(check bool) "missing base stays missing" false (Sys.file_exists missing_base)

let test_readability_checks_the_current_ledger () =
  let require = function Ok value -> value | Error detail -> Alcotest.fail detail in
  let base_path = Filename.temp_dir "workspace-ledger-readable" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let readable label expected =
      Alcotest.(check bool) label expected
        (match Ledger.observe_curator ~base_path with
         | Ledger.Missing | Ledger.Available _ -> true
         | Ledger.Unavailable _ -> false) in
    readable "an absent ledger in an existing workspace is readable" true;
    let ledger = decode (ledger_json ~claims:["c1", "Retained observation"]
      [ordinary_ref "writer" "Retained observation", claim_member "c1"]) in
    Ledger.save ~base_path ledger |> require;
    readable "a saved ledger is readable" true;
    let path = Filename.concat (Ledger.directory ~base_path) "ledger.json" in
    Fs_compat.save_file path "{broken";
    readable "a successful earlier read does not hide current corruption" false;
    Fs_compat.save_file path
      "{\"schema\":\"workspace.memory.ledger.v1\",\"claims\":[{\"claim_id\":\"c1\",\"claim\":\"orphan\"}],\"conflicts\":[],\"facts\":[]}";
    readable "valid JSON with invalid ledger references is refused" false;
    Ledger.save ~base_path ledger |> require;
    let held = path ^ ".held" in
    Unix.rename path held;
    Unix.symlink held path;
    readable "a symlink to valid ledger bytes is refused" false;
    Unix.unlink path;
    Unix.symlink (path ^ ".absent") path;
    readable "a dangling symlink is not an absent ledger" false;
    Unix.unlink path;
    Unix.mkdir path 0o700;
    readable "a directory is refused" false;
    Unix.rmdir path;
    readable "removing the ledger is a current absence" true;
    let missing_base = Filename.concat base_path "absent" in
    Alcotest.(check bool) "a missing workspace is not an empty ledger" true
      (match Ledger.observe_curator ~base_path:missing_base with
       | Ledger.Unavailable _ -> true
       | Ledger.Missing | Ledger.Available _ -> false))

let ordinary_seen facts : Os_current.t =
  let origin : Os_types.origin = { kind = Os_types.Authored; trace_id = "trace" } in
  { (ordinary []) with
    facts = List.map (fun (claim, now) -> Os_types.observed ~claim ~category:Os_types.Fact ~now ~origin) facts }

let source_bound_seen facts : Source_current.t =
  { (source_bound []) with
    facts = List.map (fun (path, claim, first_seen) : Source_current.fact ->
      { claim; first_seen; source = { path; sha256 = sha (path ^ " bytes") } }) facts }

let test_new_facts_are_oldest_first () =
  let result =
    Ledger.reconcile Ledger.empty
      [ keeper "writer"
          ~ordinary:(Context.Available (ordinary_seen ["Late claim", 30.; "Early claim", 10.; "Late claim", 30.]))
          ~source_bound:(Context.Available (source_bound_seen ["notes/a.md", "File claim", 20.]))
      ; keeper "auditor" ~ordinary:(Context.Available (ordinary_seen ["Tied claim", 20.])) ]
  in
  Alcotest.(check (list fact_ref)) "oldest first_seen first; a tie follows Keeper, store and path"
    [ ordinary_ref "writer" "Early claim"
    ; ordinary_ref "auditor" "Tied claim"
    ; source_ref "writer" "notes/a.md" "File claim"
    ; ordinary_ref "writer" "Late claim" ]
    (new_refs result);
  Alcotest.(check (list fact_ref)) "current facts keep store order, one fact per identity"
    [ ordinary_ref "writer" "Late claim"
    ; ordinary_ref "writer" "Early claim"
    ; source_ref "writer" "notes/a.md" "File claim"
    ; ordinary_ref "auditor" "Tied claim" ]
    (List.map (fun (pending : Ledger.pending_fact) -> pending.fact) result.current_facts);
  Alcotest.(check (list fact_ref)) "nothing vanished" [] result.vanished

let test_unchanged_facts_are_no_work () =
  let ledger =
    decode (ledger_json ~claims:["c1", "Build uses dune"]
              [ ordinary_ref "writer" "Build uses dune", claim_member "c1"
              ; ordinary_ref "reviewer" "Build uses dune", claim_member "c1"
              ; source_ref "writer" "notes/a.md" "File claim", excluded "local detail" ])
  in
  let result =
    Ledger.reconcile ledger
      [ keeper "writer"
          ~ordinary:(Context.Available (ordinary ~revision:9 ["Build uses dune"]))
          ~source_bound:(Context.Available (source_bound ["notes/a.md", "File claim"]))
      ; keeper "reviewer" ~ordinary:(Context.Available (ordinary ~revision:4 ["Build uses dune"])) ]
  in
  Alcotest.(check int) "no new facts after a revision-only commit" 0 (List.length result.new_facts);
  Alcotest.(check int) "no vanished facts" 0 (List.length result.vanished);
  Alcotest.check json "ledger unchanged" (Ledger.to_json ledger) (Ledger.to_json result.ledger)

let test_an_entry_that_loses_a_member_goes_and_its_other_members_are_new () =
  let ledger =
    decode (ledger_json
              ~claims:["c1", "Build uses dune"; "c2", "Tests run from the worktree root"]
              ~conflicts:["x1", "Owners disagree on the port"]
              [ ordinary_ref "writer" "Build uses dune", claim_member "c1"
              ; ordinary_ref "reviewer" "Build uses dune", claim_member "c1"
              ; ordinary_ref "writer" "Tests run from the worktree root", claim_member "c2"
              ; ordinary_ref "tester" "Tests run from the worktree root", claim_member "c2"
              ; ordinary_ref "reviewer" "Port is 8935", conflict_member "x1"
              ; ordinary_ref "auditor" "Port is 8936", conflict_member "x1"
              ; ordinary_ref "gone" "Old local note", excluded "local detail" ])
  in
  let detailed =
    Ledger.reconcile_detailed ledger
      [ keeper "writer"
          ~ordinary:(Context.Available (ordinary ["Build uses dune"; "Tests run from the worktree root"]))
      ; keeper "reviewer" ~ordinary:(Context.Available (ordinary ["Port is 8935"]))
      ; keeper "tester" ~ordinary:(Context.Available (ordinary ["Tests run from the worktree root"]))
      ; keeper "auditor" ~ordinary:(Context.Available (ordinary [])) ]
  in
  let result = detailed.reconciliation in
  Alcotest.(check (list fact_ref)) "vanished facts"
    [ ordinary_ref "auditor" "Port is 8936"
    ; ordinary_ref "gone" "Old local note"
    ; ordinary_ref "reviewer" "Build uses dune" ]
    result.vanished;
  Alcotest.(check (list string)) "partial-member claim survives alongside full claims"
    ["c1"; "c2"]
    (List.map fst (Ledger.claims result.ledger));
  Alcotest.(check (list string)) "shrank claim records surviving provenance change" ["c1"]
    (List.map (fun (c : Ledger.provenance_change) -> c.provenance.claim_id) detailed.shrank_claims);
  Alcotest.(check (list string)) "no claims retracted when at least one member remains" []
    detailed.retracted_claims;
  Alcotest.(check (list string)) "the conflict that lost a member goes" []
    (List.map fst (Ledger.conflicts result.ledger));
  Alcotest.(check (list string)) "dissolved conflict is reported in detailed reconciliation" ["x1"]
    detailed.dissolved_conflicts;
  Alcotest.(check (list fact_ref)) "surviving claim members keep their dispositions"
    [ ordinary_ref "tester" "Tests run from the worktree root"
    ; ordinary_ref "writer" "Tests run from the worktree root"
    ; ordinary_ref "writer" "Build uses dune" ]
    (List.map fst (Ledger.dispositions result.ledger));
  Alcotest.(check (list fact_ref)) "only the lone conflict survivor re-enters new_facts"
    [ ordinary_ref "reviewer" "Port is 8935" ]
    (new_refs result)

let test_unavailable_store_keeps_its_facts () =
  let ledger =
    decode (ledger_json
              [ ordinary_ref "writer" "Build uses dune", excluded "local detail"
              ; source_ref "writer" "notes/a.md" "File claim", excluded "local detail"
              ; ordinary_ref "gone" "Old claim", excluded "local detail"
              ; ordinary_ref "emptied" "Old claim", excluded "local detail" ])
  in
  let result =
    Ledger.reconcile ledger
      [ keeper "writer" ~ordinary:(Context.unreadable "EACCES")
          ~source_bound:(Context.Available (source_bound ["notes/b.md", "Other claim"]))
      ; keeper "emptied" ]
  in
  Alcotest.(check (list fact_ref)) "unreadable store loses nothing; missing store and absent keeper lose all"
    [ ordinary_ref "emptied" "Old claim"
    ; ordinary_ref "gone" "Old claim"
    ; source_ref "writer" "notes/a.md" "File claim" ]
    result.vanished;
  Alcotest.(check (list fact_ref)) "unreadable store adds nothing"
    [ source_ref "writer" "notes/b.md" "Other claim" ]
    (new_refs result)

let test_same_claim_in_two_files_is_two_facts () =
  let claim = "Port is 8935" in
  let ledger =
    decode (ledger_json
              [ source_ref "writer" "notes/a.md" claim, excluded "local detail"
              ; source_ref "writer" "notes/b.md" claim, excluded "local detail"
              ; ordinary_ref "reviewer" claim, excluded "local detail" ])
  in
  let result =
    Ledger.reconcile ledger
      [ keeper "writer" ~source_bound:(Context.Available (source_bound
          ["notes/a.md", claim; "notes/b.md", "Port is 8936"]))
      ; keeper "reviewer" ~ordinary:(Context.Available (ordinary [claim])) ]
  in
  Alcotest.(check (list fact_ref)) "only the changed file's fact vanished"
    [ source_ref "writer" "notes/b.md" claim ] result.vanished;
  Alcotest.(check (list fact_ref)) "the changed file's new claim is new"
    [ source_ref "writer" "notes/b.md" "Port is 8936" ] (new_refs result);
  Alcotest.(check (list fact_ref)) "the other file keeps its disposition"
    [ ordinary_ref "reviewer" claim; source_ref "writer" "notes/a.md" claim ]
    (List.map fst (Ledger.dispositions result.ledger))

let test_fact_refs_are_ordered_by_keeper_store_path_then_claim () =
  let ordinary keeper_id claim_sha256 = Ledger.Ordinary { keeper_id; claim_sha256 } in
  let bound keeper_id path claim_sha256 =
    Ledger.Source_bound { keeper_id; path; claim_sha256 }
  in
  let in_order =
    [ ordinary "a" "1"
    ; ordinary "a" "2"
    ; bound "a" "" "1"
    ; bound "a" "x.md" "1"
    ; bound "a" "x.md" "2"
    ; bound "a" "y.md" "1"
    ; ordinary "b" "1"
    ; bound "b" "x.md" "1"
    ]
  in
  List.iteri
    (fun i left ->
       List.iteri
         (fun j right ->
            Alcotest.(check int)
              (Printf.sprintf "ref %d against ref %d" i j)
              (Int.compare i j)
              (Int.compare (Ledger.compare_fact_ref left right) 0))
         in_order)
    in_order;
  let map =
    List.fold_left
      (fun map fact -> Ledger.Fact_map.add fact () map)
      Ledger.Fact_map.empty
      (List.rev in_order)
  in
  Alcotest.(check (list fact_ref)) "a map lists facts in that order" in_order
    (List.map fst (Ledger.Fact_map.bindings map))

let pending keeper_id claim : Ledger.pending_fact =
  { fact = ordinary_ref keeper_id claim; claim }

let applied ledger ~selected assignments =
  match Ledger.apply ledger ~selected assignments with
  | Ok updated -> updated
  | Error error -> Alcotest.fail (Ledger.apply_error_to_string error)

let test_selected_decisions_update_one_durable_ledger () =
  let writer = pending "writer" "The report is twelve pages" in
  let reviewer = pending "reviewer" "The report is twelve pages" in
  let ledger = applied Ledger.empty ~selected:[writer; reviewer]
    [ { Ledger.fact = writer.fact; decision = Ledger.Create_claim "The report is twelve pages" }
    ; { Ledger.fact = reviewer.fact; decision = Ledger.Join_new_claim writer.fact } ] in
  Alcotest.(check int) "one shared claim" 1 (List.length (Ledger.claims ledger));
  Alcotest.(check int) "both original facts retain membership" 2
    (List.length (Ledger.dispositions ledger));
  let claim_id = fst (List.hd (Ledger.claims ledger)) in
  Alcotest.(check (option int)) "two-member claim starts corroborated"
    (Some 2)
    (Option.map (fun (p : Ledger.claim_provenance) -> p.support_count)
       (Ledger.claim_provenance ledger ~claim_id));
  let newcomer = pending "auditor" "The report is about twelve pages" in
  let ledger = applied ledger ~selected:[newcomer]
      [{ Ledger.fact = newcomer.fact; decision = Ledger.Join_claim claim_id }] in
  let retained_two = Ledger.reconcile_detailed ledger
      [keeper "writer" ~ordinary:(Context.Available (ordinary [writer.claim]));
       keeper "reviewer";
       keeper "auditor" ~ordinary:(Context.Available (ordinary [newcomer.claim]))] in
  Alcotest.(check (list fact_ref)) "only the vanished review member leaves"
    [reviewer.fact] retained_two.reconciliation.vanished;
  Alcotest.(check int) "the claim survives partial member loss with 2 remaining" 1
    (List.length (Ledger.claims retained_two.reconciliation.ledger));
  Alcotest.(check (list fact_ref)) "its remaining members are NOT re-queued as new"
    [] (new_refs retained_two.reconciliation);
  Alcotest.(check (list string)) "shrank claim provenance recorded" [claim_id]
    (List.map (fun (c : Ledger.provenance_change) -> c.provenance.claim_id)
       retained_two.shrank_claims);
  let retained_one = Ledger.reconcile_detailed retained_two.reconciliation.ledger
      [keeper "writer" ~ordinary:(Context.Available (ordinary [writer.claim]));
       keeper "reviewer";
       keeper "auditor"] in
  Alcotest.(check int) "the claim still survives with 1 remaining member" 1
    (List.length (Ledger.claims retained_one.reconciliation.ledger));
  let retracted = Ledger.reconcile_detailed retained_one.reconciliation.ledger
      [keeper "writer"; keeper "reviewer"; keeper "auditor"] in
  Alcotest.(check int) "claim retracts only when 0 supporting members remain" 0
    (List.length (Ledger.claims retracted.reconciliation.ledger));
  Alcotest.(check (list string)) "retracted claim id is recorded" [claim_id]
    retracted.retracted_claims;
  Alcotest.check json "applied ledger is valid on disk" (Ledger.to_json retained_two.reconciliation.ledger)
    (Ledger.to_json (decode (Ledger.to_json retained_two.reconciliation.ledger)))

(* Molt makes room and does not judge a fact wrong, so the support a molted
   fact gave stays; a dropped fact's support ends (RFC
   shared-ledger-keeps-support-through-molt-and-revise §3.1). A molted fact is
   never a new fact, and a Keeper whose departures could not be read loses
   no ordinary support. *)
let test_a_molted_fact_keeps_its_support () =
  let kept = pending "writer" "Release notes list every fragment" in
  let gone = pending "writer" "The nightly job runs at 03:00" in
  let ledger = applied Ledger.empty ~selected:[kept; gone]
    [ { Ledger.fact = kept.fact; decision = Ledger.Create_claim kept.claim }
    ; { Ledger.fact = gone.fact; decision = Ledger.Create_claim gone.claim } ] in
  let kept_id, gone_id =
    match Ledger.claims ledger with
    | [ (a, text_a); (b, _) ] -> if String.equal text_a kept.claim then a, b else b, a
    | claims -> Alcotest.failf "expected two claims, got %d" (List.length claims)
  in
  let after = Ledger.reconcile_detailed ledger
      [ keeper "writer" ~ordinary:(Context.Available (ordinary []))
          ~departures:(molted [ observed kept.claim ]) ] in
  Alcotest.(check (list fact_ref)) "only the dropped fact vanishes" [gone.fact]
    after.reconciliation.vanished;
  Alcotest.(check (list string)) "the molted fact's claim stays" [kept_id]
    (List.map fst (Ledger.claims after.reconciliation.ledger));
  Alcotest.(check (list string)) "the dropped fact's claim is retracted" [gone_id]
    after.retracted_claims;
  Alcotest.(check (list fact_ref)) "a molted fact is not a new fact" []
    (new_refs after.reconciliation);
  let unknown = Ledger.reconcile_detailed ledger
      [ keeper "writer" ~ordinary:(Context.Available (ordinary []))
          ~departures:(Context.Unavailable (Context.gap History_read_failed "commit log unreadable")) ] in
  Alcotest.(check (list fact_ref)) "unknown departures remove no ordinary support" []
    unknown.reconciliation.vanished

(* A fact revised into a fact the ledger has not classified keeps its
   support while the new fact waits, and its claim becomes the new fact's
   previous claim (RFC shared-ledger-keeps-support-through-molt-and-revise
   §3.2). Once the curator classifies the new fact the earlier fact goes:
   the claim keeps its support when the new fact joined it and is retracted
   when the new fact went elsewhere. *)
let test_a_revised_fact_waits_for_the_curator () =
  let earlier = pending "writer" "The nightly job runs at 03:00" in
  let ledger = applied Ledger.empty ~selected:[earlier]
    [ { Ledger.fact = earlier.fact; decision = Ledger.Create_claim earlier.claim } ] in
  let claim_id = fst (List.hd (Ledger.claims ledger)) in
  let revised claim =
    let current = observed claim in
    [ keeper "writer" ~ordinary:(Context.Available (ordinary [ claim ]))
        ~departures:(Context.Available
          { Context.molted = []; extent = Full
          ; absorbed = [ { Context.earlier = observed earlier.claim; into = Os_types.memory_id current } ] }) ]
  in
  let restated = pending "writer" "The nightly job runs at 03:00 KST" in
  let waiting = Ledger.reconcile_detailed ledger (revised restated.claim) in
  Alcotest.(check (list fact_ref)) "the earlier fact stays while the new one waits" []
    waiting.reconciliation.vanished;
  Alcotest.(check (list fact_ref)) "the new fact is new" [ restated.fact ] (new_refs waiting.reconciliation);
  Alcotest.(check (list (pair fact_ref (list string)))) "the new fact names the earlier fact's claim"
    [ restated.fact, [ claim_id ] ] (Ledger.Fact_map.bindings (Ledger.previous_claim_ids waiting.reconciliation));
  let joined = applied waiting.reconciliation.ledger ~selected:[restated]
    [ { Ledger.fact = restated.fact; decision = Ledger.Join_claim claim_id } ] in
  let after_join = Ledger.reconcile_detailed joined (revised restated.claim) in
  Alcotest.(check (list fact_ref)) "once joined, the earlier fact goes" [ earlier.fact ]
    after_join.reconciliation.vanished;
  Alcotest.(check (list string)) "the claim keeps its support through the new fact" [ claim_id ]
    (List.map fst (Ledger.claims after_join.reconciliation.ledger));
  Alcotest.(check (list string)) "nothing is retracted" [] after_join.retracted_claims;
  Alcotest.(check (list (pair string string))) "the support moved to the new fact"
    [ claim_id, "writer" ]
    (List.map (fun (c : Ledger.carried_support) -> c.claim_id, c.keeper_id) after_join.carried);
  Alcotest.(check int) "moved support is not a shrink" 0 (List.length after_join.shrank_claims);
  let changed = pending "writer" "The nightly job runs at 04:00" in
  let waiting = Ledger.reconcile_detailed ledger (revised changed.claim) in
  let elsewhere = applied waiting.reconciliation.ledger ~selected:[changed]
    [ { Ledger.fact = changed.fact; decision = Ledger.Create_claim changed.claim } ] in
  let after_new = Ledger.reconcile_detailed elsewhere (revised changed.claim) in
  Alcotest.(check (list string)) "a changed fact's new claim stays, the old one is retracted" [ claim_id ]
    after_new.retracted_claims;
  Alcotest.(check int) "support that went elsewhere did not move" 0 (List.length after_new.carried);
  Alcotest.(check (list string)) "only the new claim remains" [ changed.claim ]
    (List.map snd (Ledger.claims after_new.reconciliation.ledger))

(* An ordinary memory id names a claim, not a Keeper, so another Keeper that
   already holds and classified the revised text must not stand in for the
   Keeper that revised it: the earlier fact still waits for its own Keeper's
   fact. *)
let test_a_revision_waits_for_its_own_keeper () =
  let earlier = pending "alpha" "The nightly job runs at 03:00" in
  let revised = pending "alpha" "The nightly job runs at 03:00 KST" in
  let other = pending "beta" revised.claim in
  let ledger = applied Ledger.empty ~selected:[earlier; other]
    [ { Ledger.fact = earlier.fact; decision = Ledger.Create_claim earlier.claim }
    ; { Ledger.fact = other.fact; decision = Ledger.Create_claim other.claim } ] in
  let earlier_claim =
    match List.find_opt (fun (_, text) -> String.equal text earlier.claim) (Ledger.claims ledger) with
    | Some (id, _) -> id
    | None -> Alcotest.fail "the earlier claim is missing"
  in
  let after = Ledger.reconcile_detailed ledger
      [ keeper "alpha" ~ordinary:(Context.Available (ordinary [ revised.claim ]))
          ~departures:(Context.Available
            { Context.molted = []; extent = Full
            ; absorbed =
                [ { Context.earlier = observed earlier.claim
                  ; into = Os_types.memory_id (observed revised.claim) } ] })
      ; keeper "beta" ~ordinary:(Context.Available (ordinary [ other.claim ])) ] in
  Alcotest.(check (list fact_ref)) "the earlier fact waits for its own Keeper's fact" []
    after.reconciliation.vanished;
  Alcotest.(check (list (pair fact_ref (list string)))) "the previous claim names alpha's fact"
    [ revised.fact, [ earlier_claim ] ] (Ledger.Fact_map.bindings (Ledger.previous_claim_ids after.reconciliation))

(* The same rule through the stores a Keeper writes: the context reads the
   departures from the Keeper's commit log against its snapshot. *)
let test_the_context_reads_molted_facts_from_the_commit_log () =
  let module Machine = Masc.Librarian_machine in
  let module Store = Masc.Librarian_store in
  let module Log = Masc.Librarian_log in
  let module Log_store = Masc.Librarian_log_store in
  let module Direct = Masc.Librarian_direct in
  let module Effects = Masc.Librarian_effects in
  let module Turn_log = Masc.Keeper_turn_log in
  let module Turn_store = Masc.Keeper_turn_log_store in
  let base_path = Filename.temp_dir "workspace-ledger-molt" "" in
  let turns_dir = Filename.temp_dir "workspace-ledger-molt-turns" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path; Fs_compat.remove_tree turns_dir)
  @@ fun () ->
  let keeper_id = "writer" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Fs_compat.mkdir_p keepers_dir;
  let place : Machine.place = { memory_dir = keepers_dir; turns_dir; keeper_id } in
  let turn_log =
    match Turn_log.Log_id.of_string (String.make 32 'a') with
    | Some id -> id
    | None -> Alcotest.fail "the test log id is not 32 hexadecimal characters"
  in
  let mark : Turn_log.mark =
    { trace = "trace-1"; closed_messages = 0; session = ""; history_bytes = 0
    ; internal_bytes = 0; chat_bytes = 0; external_rows = 0 }
  in
  (match
     Turn_store.append
       ~path:(Turn_store.path_for_keepers_dir ~keepers_dir:turns_dir ~keeper_id)
       ~at_end:0
       (Turn_log.Log_started { id = turn_log; at = 50.0; mark }, [])
   with
   | Ok (_ : Turn_store.appended) -> ()
   | Error (_ : Turn_store.append_error) -> Alcotest.fail "the turn log of the fixture was not written");
  let state =
    Machine.booted place ~at:100.0 ~lane:None ~last_ask:0 (Machine.boot place ~at:100.0)
  in
  let remember claim =
    Direct.Remember { claim; category = Os_types.Constraint; basis = Os_types.Observed Os_types.Transcript }
  in
  let write state ~at claim =
    match Machine.write place state ~at ~by:Effects.Keeper ~trace:"turn" (remember claim) with
    | state, Machine.Written commit -> state, commit
    | ( (_ : Machine.t)
      , ( Machine.Already_held | Machine.Already_done | Machine.Already_absent | Machine.Refused _
        | Machine.Not_a_snapshot _ | Machine.Recovery_required _ | Machine.Unavailable _ ) ) ->
      Alcotest.fail "the write of the fixture was not committed"
  in
  let molted_claim = "Release notes list every fragment"
  and dropped_claim = "The nightly job runs at 03:00"
  and current_claim = "Reviews name the head they read" in
  let state, (_ : Log.commit) = write state ~at:201.0 molted_claim in
  let state, (_ : Log.commit) = write state ~at:202.0 dropped_claim in
  let state, last = write state ~at:203.0 current_claim in
  let held =
    match state.Machine.state with
    | Machine.Idle { store; seen_turns = (_ : Machine.turn_version option) } -> (Store.memory store).facts
    | Machine.Asking _ | Machine.Resting _ | Machine.Refused_at_bottom _ | Machine.Stopped _ ->
      Alcotest.fail "the store of the fixture is not idle"
  in
  let fact_of claim =
    match List.find_opt (fun (fact : Os_types.fact) -> String.equal fact.claim claim) held with
    | Some fact -> fact
    | None -> Alcotest.fail ("the fixture does not hold " ^ claim)
  in
  let snapshot : Os_current.t =
    { revision = last.revision + 1
    ; updated_at = 204.0
    ; source = { kind = Os_current.Librarian; trace_id = "trace" }
    ; facts = [ fact_of current_claim ]
    ; change =
        { added = []; removed = [ fact_of molted_claim; fact_of dropped_claim ]; retained = 1
        ; invalidated = [] } }
  in
  let bytes = Masc.Keeper_memory_os_snapshot_codec.snapshot_bytes snapshot in
  let current_path = Os_current.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let line =
    Log.Committed
      { last with
        seq = last.seq + 1
      ; at = 204.0
      ; basis = last.after
      ; revision = snapshot.revision
      ; after = Masc.Librarian_envelope.digest snapshot
      ; effects =
          { Effects.empty with
            removed =
              [ fact_of molted_claim, Effects.Molted { reason = "make room" }
              ; fact_of dropped_claim, Effects.Dropped { reason = "nothing uses it" } ] } }
  in
  let log_path = Log_store.path_for_keepers_dir ~keepers_dir ~keeper_id in
  (match Log_store.append ~path:log_path ~at_end:(Unix.stat log_path).st_size line with
   | Ok (_ : Log_store.appended) -> ()
   | Error (_ : Log_store.append_error) -> Alcotest.fail "the answer line of the fixture was not written");
  (match Fs_compat.save_file_atomic_strict current_path bytes
   with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  let all = List.map (pending keeper_id) [ molted_claim; dropped_claim; current_claim ] in
  let ledger =
    applied Ledger.empty ~selected:all
      (List.map (fun (p : Ledger.pending_fact) ->
         { Ledger.fact = p.fact; decision = Ledger.Create_claim p.claim }) all)
  in
  let collect () =
    match Context.collect ~base_path with
    | Ok context -> Context.keepers context
    | Error detail -> Alcotest.fail detail
  in
  let keepers = collect () in
  let observe ~reads_keeper =
    let sources =
      List.map (fun claim -> keeper_id, Os_types.memory_id (fact_of claim))
        [molted_claim; dropped_claim; current_claim; current_claim]
    in
    Context.observe_originals ~base_path ~reads_keeper ~sources
  in
  let states = observe ~reads_keeper:(String.equal keeper_id) in
  let state claim = states ~keeper_id ~memory_id:(Os_types.memory_id (fact_of claim)) in
  Alcotest.(check bool) "the same source read distinguishes archive, withdrawal and current"
    true (state molted_claim = Context.Archived_by_molt
          && state dropped_claim = Context.Not_in_snapshot
          && state current_claim = Context.In_snapshot);
  let claim_id text = Os_types.memory_id (fact_of text) in
  let statements claims =
    Context.observe_statements ~base_path ~reads_keeper:(String.equal keeper_id)
      ~sources:(List.map (fun text -> keeper_id, claim_id text) claims) ~keeper_id
  in
  let selected = statements [current_claim; molted_claim; dropped_claim] in
  Alcotest.(check bool) "proposal comparisons show only current original text" true
    (selected ~memory_id:(claim_id current_claim) = Context.Available current_claim
     && selected ~memory_id:(claim_id molted_claim) = Context.Missing
     && selected ~memory_id:(claim_id dropped_claim) = Context.Missing);
  Alcotest.(check bool) "an unrequested sibling is not evidence" true
    (match statements [molted_claim] ~memory_id:(claim_id current_claim) with
     | Context.Unavailable _ -> true
     | Missing | Available _ -> false);
  let only_archived =
    Context.observe_originals ~base_path ~reads_keeper:(String.equal keeper_id)
      ~sources:[keeper_id, Os_types.memory_id (fact_of molted_claim)]
  in
  Alcotest.(check bool) "a page never discloses a current ID it did not request"
    true (only_archived ~keeper_id ~memory_id:(Os_types.memory_id (fact_of current_claim))
          = Context.Unresolved);
  let denied = observe ~reads_keeper:(Fun.const false) in
  Alcotest.(check bool) "an unreadable source supplies no current evidence" true
    (denied ~keeper_id ~memory_id:(Os_types.memory_id (fact_of current_claim)) = Context.Unresolved);
  Alcotest.(check (list string)) "the context names the molted fact" [ molted_claim ]
    (List.concat_map
       (fun (k : Context.keeper) ->
          match k.departures with
          | Context.Available departures ->
            List.map (fun (f : Os_types.fact) -> f.claim) departures.molted
          | Context.Missing | Context.Unavailable _ -> [])
       keepers);
  let after = Ledger.reconcile_detailed ledger keepers in
  Alcotest.(check (list fact_ref)) "only the dropped fact vanishes"
    [ ordinary_ref keeper_id dropped_claim ] after.reconciliation.vanished;
  Alcotest.(check (list string)) "the molted and current claims stay"
    (List.sort String.compare [ molted_claim; current_claim ])
    (List.sort String.compare (List.map snd (Ledger.claims after.reconciliation.ledger)));
  let keep_unknown ?reasons label =
    let samples = collect () in
    let retained = Ledger.reconcile_detailed ledger samples in
    Alcotest.(check (list fact_ref)) label [] retained.reconciliation.vanished;
    Option.iter (fun expected ->
      match samples with
      | [ { Context.ordinary = Available _; departures = Unavailable { reason; also; _ }; _ } ] ->
        let sorted = List.sort Stdlib.compare in
        Alcotest.(check bool) (label ^ ": known current facts, exact history gaps")
          true (sorted (reason :: also) = sorted expected)
      | _ -> Alcotest.fail "expected readable facts and unconfirmed changes") reasons;
    Alcotest.(check bool) "departures unknown" true
      (match samples with
       | [ { Context.departures = Unavailable _ | Available { extent = Since_start []; _ }; _ } ] -> true
       | _ -> false)
  in
  let save path content =
    match Fs_compat.save_file_atomic_strict path content with
    | Ok () -> ()
    | Error detail -> Alcotest.fail detail
  in
  let earlier = Result.get_ok (Masc.Librarian_archive.history log_path) in
  let journal = In_channel.with_open_bin log_path In_channel.input_all in
  let last_at =
    match Log_store.read_tail log_path with
    | Ok (Written { last_at; _ }) -> last_at
    | _ -> Alcotest.fail "fixture log missing"
  in
  save log_path (String.sub journal 0 last_at);
  keep_unknown "last complete line is older than the file";
  Alcotest.(check bool) "a split store cannot vouch for a proposal" true
    (match statements [current_claim] ~memory_id:(claim_id current_claim) with
     | Context.Unavailable { reason = Store_mismatch; _ } -> true
     | Unavailable _ | Available _ | Missing -> false);
  Sys.remove log_path;
  keep_unknown "missing log preserves prior claims";
  (match collect () with
   | [ { Context.ordinary = Available standalone; _ } ] ->
     Alcotest.(check int) "standalone current facts remain visible" 1 (List.length standalone.facts)
   | _ -> Alcotest.fail "a missing journal must not hide the snapshot");
  (* A new Started imports the surviving file. While the prefix
     remains unknown we can still prove a later, explicit retraction. *)
  let reopen at =
    match Store.boot ~memory_dir:keepers_dir ~turns_dir ~keeper_id ~at with
    | Ok store -> store
    | Error _ -> Alcotest.fail "could not reopen the store"
  in
  (* An older removal sidecar says A was dropped, before A was
     re-added and molted in the journal that no longer exists. *)
  let archive_path = Log_store.archive_path_of_log_path log_path in
  let legacy = Yojson.Safe.to_string (`Assoc
    [ "fact", Os_types.fact_to_json (fact_of molted_claim)
    ; "removal", Masc.Librarian_log_codec.removal_to_json (Effects.Dropped { reason = "earlier" })
    ; "at", `Float 10.; "line_at", `Int 0 ]) ^ "\n" in
  save archive_path legacy;
  let restarted = reopen 220. in
  let initial = In_channel.with_open_bin log_path In_channel.input_all in
  (match Store.compact_log restarted ~at:220.1 with
   | Error _ -> Alcotest.fail "an imported checkpoint"
   | Ok _ -> ());
  Sys.remove archive_path;
  keep_unknown "the first checkpoint alone cannot certify an import";
  save log_path initial;
  save archive_path legacy;
  (match Masc.Librarian_archive.read log_path ~current:snapshot.facts with
   | Ok { left = [ prior ]; _ } -> Alcotest.(check string) "search retains the old row"
       molted_claim prior.fact.claim
   | _ -> Alcotest.fail "expected the inherited sidecar");
  keep_unknown "booting from surviving bytes cannot prove older exits";
  let state =
    Machine.booted place ~at:221. ~lane:None ~last_ask:0 (Ok restarted)
  in
  let later = pending keeper_id "New evidence after the cut" in
  let state, _ = write state ~at:222. later.claim in
  let combined = applied ledger ~selected:[later]
      [ { Ledger.fact = later.fact; decision = Ledger.Create_claim later.claim } ] in
  let check_exits label expected =
    Alcotest.(check (list fact_ref)) label expected
      (Ledger.reconcile_detailed combined (collect ())).reconciliation.vanished
  in
  check_exits "new commit cannot erase older uncertainty" [];
  let store =
    match Machine.write place state ~at:223. ~by:Effects.Keeper ~trace:"cut"
            (Direct.Retract { id = Os_types.memory_id_of_claim later.claim; reason = "expired" }) with
    | { state = Idle { store; _ }; _ }, Written _ -> store
    | _ -> Alcotest.fail "explicit retraction after cut did not commit"
  in
  check_exits "only the new exit is proven" [ later.fact ];
  (* A surviving modern archive can also re-use the same sequences.
     Its earlier #1 and #2 must neither replace nor silence new ones. *)
  Result.get_ok (Masc.Librarian_archive.write_history ~archive_path earlier);
  let content path = In_channel.with_open_bin path In_channel.input_all in
  let before = content log_path, content archive_path in
  check_exits "prior detailed sequences cannot hide later retraction" [later.fact];
  let history, observation = Result.get_ok (Masc.Librarian_archive.read_with_journal log_path
      ~current:snapshot.facts) in
  Alcotest.(check bool) "distinct journals cannot establish a negative search" false
    observation.continuous;
  let claims = List.map (fun (row : Masc.Librarian_archive.left) -> row.fact.claim) history.left in
  Alcotest.(check bool) "old history is still searchable" true (List.mem molted_claim claims);
  Alcotest.(check bool) "a newer retraction cannot be shadowed by an old sequence" true
    (List.mem later.claim claims);
  (match Store.compact_log store ~at:223.1 with
   | Ok _ -> Alcotest.fail "mixed incarnations cannot overwrite one another"
   | Error _ -> ());
  Alcotest.(check bool) "preserve both journals" true
    (before = (content log_path, content archive_path));
  let rows = In_channel.with_open_bin log_path In_channel.input_lines in
  (match rows with
   | [ first; _; last ] ->
     save log_path (first ^ "\n" ^ last ^ "\n");
     check_exits "old detail cannot fill a new hole" [];
     let conflict =
       match Masc.Librarian_log_codec.of_json (Yojson.Safe.from_string last) with
       | Ok (Log.Committed c) ->
         Masc.Librarian_log_codec.to_json (Log.Committed { c with effects = Effects.empty })
       | _ -> Alcotest.fail "a valid removal was expected" in
     save log_path (fst before ^ Yojson.Safe.to_string conflict ^ "\n");
     let found = Result.get_ok (Masc.Librarian_archive.read log_path ~current:snapshot.facts) in
     Alcotest.(check bool) "an ambiguous new sequence proves no withdrawal" false
       (List.exists (fun (row : Masc.Librarian_archive.left) -> row.fact.claim = later.claim) found.left);
     check_exits "a disputed new sequence cannot retire support" [];
     save log_path (fst before)
   | _ -> Alcotest.fail "expected the start and two commits");
  save archive_path legacy;
  let ending, last_at =
    match Log_store.read_tail log_path with
    | Ok (Written { last = Committed line; last_at; _ }) -> line, last_at
    | _ -> Alcotest.fail "missing new exit"
  in
  let terminal = fst (List.hd ending.effects.removed) in
  let chain reason =
    let effects =
      { ending.effects with removed =
          [ fact_of molted_claim, Effects.Revised_into (Os_types.memory_id_of_claim dropped_claim)
          ; fact_of dropped_claim, Effects.Merged_into (Os_types.memory_id terminal)
          ; terminal, reason ] }
    in
    let line = Log.Committed { ending with effects } in
    save log_path (String.sub (fst before) 0 last_at ^
      Yojson.Safe.to_string (Masc.Librarian_log_codec.to_json line) ^ "\n")
  in
  chain (Effects.Molted { reason = "capacity" });
  check_exits "a molted terminal is not a withdrawal" [];
  chain (Effects.Retracted { by = Keeper; reason = "expired" });
  let exited = (Ledger.reconcile_detailed combined (collect ())).reconciliation.vanished in
  Alcotest.(check int) "a withdrawn terminal ends the whole chain" 3 (List.length exited);
  List.iter (fun id -> Alcotest.(check bool) "the expected link left" true (List.mem id exited))
    [ordinary_ref keeper_id molted_claim; ordinary_ref keeper_id dropped_claim; later.fact];
  save log_path (fst before);
  let checkpoint store at =
    match Store.compact_log store ~at with
    | Ok _ -> check_exits "checkpoint retains the cut and witnessed exit" [ later.fact ]
    | Error _ -> Alcotest.fail "a known cut allows checkpoints"
  in
  checkpoint store 224.;
  let remove_counts () =
    let rows = In_channel.with_open_bin archive_path In_channel.input_lines in
    let keep = List.filter (fun row -> not (String.starts_with ~prefix:"[\"librarian.id_counts.v1\"" row)) rows in
    Alcotest.(check int) "one lower-bound header removed" 1 (List.length rows - List.length keep);
    save archive_path (String.concat "\n" keep ^ "\n")
  in
  remove_counts ();
  check_exits "loss of just the counter header cannot certify older exits" [later.fact];
  checkpoint (reopen 225.) 226.;
  (* A live legacy checkpoint without earlier details has a known
     suffix. An explicit exit in the suffix remains effective. *)
  save archive_path legacy;
  let state = Machine.booted place ~at:227. ~lane:None ~last_ask:0 (Ok (reopen 227.)) in
  let state, _ = write state ~at:228. later.claim in
  check_exits "legacy prefix is still unknown" [];
  let store =
    match Machine.write place state ~at:229. ~by:Effects.Keeper ~trace:"legacy"
            (Direct.Retract { id = Os_types.memory_id_of_claim later.claim; reason = "ended" }) with
    | { state = Idle { store; _ }; _ }, Written _ -> store
    | _ -> Alcotest.fail "retraction following a legacy checkpoint did not commit"
  in
  check_exits "the later exit is already known before folding" [later.fact];
  checkpoint store 230.;
  checkpoint (reopen 231.) 232.;
  Sys.remove archive_path;
  save current_path bytes;
  save log_path journal;
  save current_path (bytes ^ " ");
  keep_unknown "revision alone cannot validate the projection";
  let unresolved = Ledger.reconcile Ledger.empty (collect ()) in
  Alcotest.(check int) "unconfirmed facts never become new evidence" 0 (List.length unresolved.new_facts);
  save current_path bytes;
  let first = String.index journal '\n' + 1 in
  let second = String.index_from journal first '\n' + 1 in
  let rest = String.sub journal second (String.length journal - second) in
  save log_path (String.sub journal 0 first ^ rest);
  keep_unknown ~reasons:[Context.History_sequence_unconfirmed]
    "missing sequence cannot retire a ledger claim";
  save log_path (String.sub journal 0 first ^ "malformed\n" ^ rest);
  keep_unknown ~reasons:[Context.History_unreadable_entries; History_sequence_unconfirmed]
    "bad historical row keeps claims";
  save log_path (String.sub journal 0 first ^ "malformed\n" ^
    String.sub journal first (String.length journal - first));
  keep_unknown ~reasons:[Context.History_unreadable_entries]
    "a damaged line between all known changes does not prove a missing sequence";
  save log_path journal;
  Sys.remove current_path;
  keep_unknown "discover a Keeper from just the journal";
  save log_path "unfinished";
  keep_unknown "a fragment cannot establish an empty Keeper";
  let archive_path = Log_store.archive_path_of_log_path log_path in
  Sys.remove log_path;
  save archive_path "unreadable\n";
  keep_unknown "discover a Keeper from just the archive";
  Sys.remove archive_path;
  save log_path journal;
  save current_path bytes;
  let only_the_dropped_fact_vanishes label =
    Alcotest.(check (list fact_ref)) label [ ordinary_ref keeper_id dropped_claim ]
      (Ledger.reconcile_detailed ledger (collect ())).reconciliation.vanished
  in
  only_the_dropped_fact_vanishes "a complete read restores the original decision";
  (* An operator adopts a snapshot that lacks the current fact. No row of the
     journal withdraws that fact. *)
  let outside : Os_current.t =
    { snapshot with
      revision = snapshot.revision + 1
    ; facts = []
    ; change = { added = []; removed = []; retained = 0; invalidated = [] } }
  in
  save current_path (Masc.Keeper_memory_os_snapshot_codec.snapshot_bytes outside);
  let store =
    match
      Store.adopt ~memory_dir:keepers_dir ~turns_dir ~keeper_id ~at:300. ~by:"operator"
        ~observed:(Masc.Librarian_envelope.digest outside)
    with
    | Ok (store, _) -> store
    | Error _ -> Alcotest.fail "the snapshot was not adopted"
  in
  only_the_dropped_fact_vanishes "an adopted snapshot withdraws nothing";
  (match Store.compact_log store ~at:301. with
   | Ok _ -> ()
   | Error _ -> Alcotest.fail "a journal with an adoption allows checkpoints");
  only_the_dropped_fact_vanishes "nor does it once the journal is compacted"

let test_departures_after_a_cut_are_per_keeper () =
  let shared = "Previously supported" in
  let a = pending "alpha" shared and b = pending "beta" shared in
  let ledger = applied Ledger.empty ~selected:[a; b]
      [ { Ledger.fact = a.fact; decision = Ledger.Create_claim "Alpha" }
      ; { Ledger.fact = b.fact; decision = Ledger.Create_claim "Beta" } ] in
  let partial name exits =
    keeper name ~ordinary:(Context.Available (ordinary []))
      ~departures:(Context.Available { molted = []; absorbed = []; extent = Since_start exits })
  in
  let keepers = [partial "alpha" [sha shared]; partial "beta" []] in
  Alcotest.(check (list fact_ref)) "same text, different Keeper retains support"
    [ a.fact ] (Ledger.reconcile ledger keepers).vanished;
  Alcotest.(check (list fact_ref)) "inconsistent duplicate inventory keeps both supports"
    [] (Ledger.reconcile ledger (partial "alpha" [] :: keepers)).vanished

let test_update_locked_round_trip () =
  let require = function Ok v -> v | Error e -> Alcotest.fail e in
  let base_path = Filename.temp_dir "workspace-ledger-update" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let writer = pending "writer" "Locked update persists atomically" in
    let saved =
      Ledger.update ~base_path (fun current ->
        Ledger.apply current ~selected:[writer]
          [{ Ledger.fact = writer.fact; decision = Ledger.Create_claim writer.claim }]
        |> Result.map_error Ledger.apply_error_to_string)
      |> require
    in
    let loaded = Ledger.load ~base_path |> require in
    Alcotest.(check json) "reloaded ledger matches locked update"
      (Ledger.to_json saved) (Ledger.to_json loaded))

let test_locked_assignment_destinations () =
  let require = function Ok v -> v | Error e -> Alcotest.fail e in
  let make selected rows =
    Ledger.prepare ~selected rows |> Result.map_error Ledger.apply_error_to_string |> require in
  let base_path = Filename.temp_dir "workspace-ledger-result" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let creator = pending "north" "The gate opens at noon" in
  let file : Ledger.pending_fact =
    { fact = source_ref "south" "hours.md" creator.claim; claim = creator.claim } in
  let aside = pending "east" "An unrelated question" in
  let plan = make [creator; file; aside]
      [ { Ledger.fact = file.fact; decision = Ledger.Join_new_claim creator.fact }
      ; { Ledger.fact = creator.fact; decision = Ledger.Create_claim creator.claim }
      ; { Ledger.fact = aside.fact; decision = Ledger.Exclude "out of scope" } ] in
  let saved, batch = Ledger.apply_plan_locked ~base_path plan |> require in
  Alcotest.(check int) "one supporter beyond the founder" 1 batch.join_support_gains;
  let stored = Ledger.load ~base_path |> require in
  Alcotest.check json "the result is the saved snapshot" (Ledger.to_json stored) (Ledger.to_json saved);
  let claim_id = match batch.changes with
    | [ Ledger.Claim_created (source, claim); Fact_excluded { fact; reason }; Claim_joined (proof, joined) ] ->
      Alcotest.(check bool) "the source identities stayed attached" true
        (source = creator.fact && fact = aside.fact && proof = file.fact);
      Alcotest.(check bool) "the reason came from the disposition" true
        (Ledger.disposition stored fact = Some (Ledger.Excluded reason));
      Alcotest.(check bool) "the file already supports both reported stages" true
        (claim = joined && claim.stage = Ledger.Crystallized && claim.support_count = 2
         && Ledger.claim_provenance stored ~claim_id:claim.claim_id = Some claim);
      claim.claim_id
    | _ -> Alcotest.fail "missing resolved assignments" in
  let extra = pending "west" "Opens at twelve" in
  let join = make [extra] [{ Ledger.fact = extra.fact; decision = Ledger.Join_claim claim_id }] in
  let _, joined = Ledger.apply_plan_locked ~base_path join |> require in
  Alcotest.(check int) "a new Keeper on an existing claim" 1 joined.join_support_gains;
  (match joined.changes with
   | [Ledger.Claim_joined (fact, entry)] ->
     Alcotest.(check bool) "an existing destination reflects the latest join" true
       (fact = extra.fact && entry.claim_id = claim_id && entry.support_count = 3)
   | _ -> Alcotest.fail "missing join");
  let again = pending "west" "The midday update" in
  let first = pending "east" "The noon opening is confirmed" in
  let second = pending "east" "The noon opening was announced" in
  let join_many facts =
    let rows = List.map (fun (item : Ledger.pending_fact) ->
      { Ledger.fact = item.fact; decision = Ledger.Join_claim claim_id }) facts in
    Ledger.apply_plan_locked ~base_path (make facts rows) |> require
  in
  let _, mixed = join_many [second; again; first] in
  Alcotest.(check int) "two facts from a new Keeper and one from a prior supporter"
    1 mixed.join_support_gains;
  let latest, more = join_many [pending "east" "The noon schedule has a second source"] in
  Alcotest.(check int) "another source from a supporter adds no Keeper" 0 more.join_support_gains;
  let final = Option.get (Ledger.claim_provenance latest ~claim_id) in
  Alcotest.(check (list string)) "the stored set agrees with all three gains"
    ["east"; "north"; "south"; "west"] final.supporting_keepers;
  let another = pending "north" "A new decision" in
  let stale = make [another; extra]
      [ { Ledger.fact = another.fact; decision = Ledger.Create_claim another.claim }
      ; { Ledger.fact = extra.fact; decision = Ledger.Join_claim claim_id } ] in
  Alcotest.(check bool) "a stale plan supplies no partial results" true
    (Result.is_error (Ledger.apply_plan_locked ~base_path stale));
  let after = Ledger.load ~base_path |> require in
  Alcotest.check json "no earlier row was saved" (Ledger.to_json latest) (Ledger.to_json after)

let test_group_identity_follows_sources_and_never_reuses_a_live_group () =
  let first = pending "north" "Open at noon" in
  let second = pending "south" "Opens at 12" in
  let later = pending "east" "Open at midday" in
  let grouped ledger (creator : Ledger.pending_fact) (other : Ledger.pending_fact) text =
    applied ledger ~selected:[ first; second ]
      [ { Ledger.fact = other.fact; decision = Ledger.Join_new_claim creator.fact }
      ; { Ledger.fact = creator.fact; decision = Ledger.Create_claim text } ] in
  let id ledger (source : Ledger.pending_fact) =
    match Ledger.disposition ledger source.fact with
    | Some (Ledger.Claim_member id) -> id
    | Some (Ledger.Conflict_member _ | Excluded _) | None -> Alcotest.fail "missing claim" in
  let ledger = grouped Ledger.empty first second "Opening at noon" in
  let original = id ledger first in
  Alcotest.(check string) "same founders, different creator and different wording" original
    (id (grouped Ledger.empty second first "Opening at 12:00") second);
  let ledger = applied ledger ~selected:[later]
      [{ Ledger.fact = later.fact; decision = Ledger.Join_claim original }] in
  let after = Ledger.reconcile ledger
      [keeper "north"; keeper "south";
       keeper "east" ~ordinary:(Context.Available (ordinary [later.claim]))] in
  let returned = grouped after.ledger first second "Opening at noon" in
  Alcotest.(check string) "the surviving group stays on its old id" original (id returned later);
  Alcotest.(check bool) "a new decision cannot silently join a surviving group" false
    (String.equal original (id returned first));
  Alcotest.(check string) "the new pair is still together" (id returned first) (id returned second);
  let plan = match Ledger.prepare ~selected:[first]
          [ { Ledger.fact = first.fact; decision = Ledger.Create_claim first.claim } ] with
    | Ok plan -> plan | Error e -> Alcotest.fail (Ledger.apply_error_to_string e) in
  Alcotest.(check bool) "a concurrent classification cannot be overwritten" true
    (Ledger.apply_plan returned plan = Error Ledger.Already_disposed)

let test_apply_refuses_unselected_or_missing_decisions () =
  let writer = pending "writer" "Build uses OCaml" in
  let reviewer = pending "reviewer" "Build uses OCaml" in
  let decision fact : Ledger.assignment =
    { fact; decision = Ledger.Create_claim "Build uses OCaml" } in
  let refused expected selected assignments =
    match Ledger.apply Ledger.empty ~selected assignments with
    | Error error when error = expected -> ()
    | Error error -> Alcotest.fail ("wrong refusal: " ^ Ledger.apply_error_to_string error)
    | Ok _ -> Alcotest.fail "invalid batch was applied" in
  refused Ledger.Missing_assignment [writer; reviewer] [decision writer.fact];
  refused Ledger.Unselected_fact [writer] [decision reviewer.fact];
  refused Ledger.Duplicate_assignment [writer; reviewer]
    [decision writer.fact; decision writer.fact];
  refused (Ledger.Unknown_claim "absent") [writer]
    [{ Ledger.fact = writer.fact; decision = Ledger.Join_claim "absent" }];
  let trial = applied Ledger.empty ~selected:[writer] [decision writer.fact] in
  let new_claim_id = fst (List.hd (Ledger.claims trial)) in
  refused (Ledger.Unknown_claim new_claim_id) [writer; reviewer]
    [ decision writer.fact
    ; { Ledger.fact = reviewer.fact; decision = Ledger.Join_claim new_claim_id } ];
  refused Ledger.Blank_value [writer]
    [{ Ledger.fact = writer.fact; decision = Ledger.Exclude " " }]

let test_ordinary_absence_uses_fact_identity_and_all_dispositions () =
  let database = decode (ledger_json ~claims:["c", "shared"] ~conflicts:["x", "conflict"]
    [ordinary_ref "writer" "shared", claim_member "c";
     source_ref "writer" "file" "source-only", claim_member "c";
     ordinary_ref "writer" "conflict", conflict_member "x";
     ordinary_ref "writer" "excluded", excluded "not shared"]) in
  let observed = Ledger.ordinary_absence database
    [keeper "writer" ~ordinary:(Context.Available (ordinary
       ["shared"; "shared"; "source-only"; "conflict"; "excluded"; "new"]))
       ~source_bound:(Context.Available (source_bound ["file", "source-only"]));
     keeper "reviewer" ~ordinary:(Context.Available (ordinary ["shared"]))
       ~source_bound:(Context.unreadable "source read failed")] in
  Alcotest.(check bool) "same Keeper duplicates collapse; another Keeper and source store stay distinct"
    true (observed = Ledger.Complete {facts=6; absent=3; available_stores=2; missing_stores=0})

let test_absence_uses_original_ledger_not_reclassification_queue () =
  let database =
    decode
      (ledger_json ~claims:[ "c", "shared" ] ~conflicts:[ "x", "disputed" ]
         [ ordinary_ref "writer" "shared", claim_member "c"
         ; ordinary_ref "reviewer" "shared", claim_member "c"
         ; ordinary_ref "writer" "mine", conflict_member "x"
         ; ordinary_ref "reviewer" "theirs", conflict_member "x"
         ])
  in
  let keepers =
    [ keeper "writer" ~ordinary:(Context.Available (ordinary [ "shared"; "mine" ]))
    ; keeper "reviewer"
    ]
  in
  let detailed = Ledger.reconcile_detailed database keepers in
  Alcotest.(check (list string))
    "partial-member claim survives shrinkage instead of forcing reclassification"
    [ "c" ]
    (List.map (fun (p : Ledger.provenance_change) -> p.provenance.claim_id) detailed.shrank_claims);
  Alcotest.(check int)
    "lost conflict member makes only the retained conflict member pending for reclassification"
    1
    (List.length detailed.reconciliation.new_facts);
  Alcotest.(check bool) "retained members remain present in the observed durable ledger" true
    (Ledger.ordinary_absence database keepers
     = Ledger.Complete { facts = 2; absent = 0; available_stores = 1; missing_stores = 1 })

let test_absence_preserves_unreadable_ordinary_stores () =
  Alcotest.(check bool) "a failed store leaves only a lower bound" true
    (Ledger.ordinary_absence Ledger.empty
      [keeper "read" ~ordinary:(Context.Available (ordinary ["fact"])); keeper "missing";
       keeper "broken" ~ordinary:(Context.unreadable "bad snapshot")] =
     Ledger.Partial {counts={facts=1; absent=1; available_stores=1; missing_stores=1}; unavailable_stores=1});
  Alcotest.(check bool) "all unavailable is not a measured zero" true
    (Ledger.ordinary_absence Ledger.empty [keeper "broken" ~ordinary:(Context.unreadable "bad snapshot")] =
     Ledger.Partial {counts={facts=0; absent=0; available_stores=0; missing_stores=0}; unavailable_stores=1});
  Alcotest.(check bool) "missing is known empty and distinct from a readable empty snapshot" true
    (Ledger.ordinary_absence Ledger.empty [keeper "missing";
       keeper "empty" ~ordinary:(Context.Available (ordinary []))] =
     Ledger.Complete {facts=0; absent=0; available_stores=1; missing_stores=1})

let test_reconciliation_uses_its_own_observation () =
  let require = function Ok value -> value | Error detail -> Alcotest.fail detail in
  let base_path = Filename.temp_dir "workspace-reconcile" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let file = source_ref "writer" "map.md" "Old path" in
  let other = ordinary_ref "visitor" "Still here" in
  let ledger wording description reason =
    ledger_json ~claims:["c", wording] ~conflicts:["x", description]
      [ file, claim_member "c"
      ; other, excluded reason
      ; ordinary_ref "reader" "Another path", conflict_member "x"
      ; ordinary_ref "reviewer" "No path", conflict_member "x" ]
    |> decode in
  let original = ledger "Old path" "Routes" "Private" in
  Ledger.save ~base_path original |> require;
  let observed = Ledger.load ~base_path |> require in
  let planned = Ledger.reconcile_detailed observed [] in
  Alcotest.(check (list string)) "the prepared batch would retract the claim"
    ["c"] planned.retracted_claims;
  List.iter (fun intervening ->
    Ledger.save ~base_path intervening |> require;
    Alcotest.(check bool) "even a change with the same group sizes invalidates the batch"
      true (Result.is_error (Ledger.commit_reconciliation ~base_path planned));
    let kept = Ledger.load ~base_path |> require in
    Alcotest.check json "a stale retraction cannot erase the writer's update"
      (Ledger.to_json intervening) (Ledger.to_json kept))
    [ ledger "New path" "Routes" "Private"
    ; ledger "Old path" "New dispute" "Private"
    ; ledger "Old path" "Routes" "New reason" ];
  let latest = Ledger.load ~base_path |> require in
  let current = Ledger.reconcile_detailed latest [] in
  let saved = Ledger.commit_reconciliation ~base_path current |> require in
  Alcotest.check json "the fresh reconciliation applied" (Ledger.to_json Ledger.empty)
    (Ledger.to_json saved.ledger);
  Alcotest.check json "the change survived reload" (Ledger.to_json saved.ledger)
    (Ledger.to_json (Ledger.load ~base_path |> require))

let test_corroboration_stage_recomputes_on_shrink () =
  let sb_claim = "Release port is 8935" in
  let writer_sb : Ledger.pending_fact =
    { fact = source_ref "writer" "docs/ports.md" sb_claim; claim = sb_claim }
  in
  let reviewer = pending "reviewer" sb_claim in
  let auditor = pending "auditor" sb_claim in
  let ledger =
    applied Ledger.empty ~selected:[ writer_sb; reviewer; auditor ]
      [ { Ledger.fact = writer_sb.fact; decision = Ledger.Create_claim sb_claim }
      ; { Ledger.fact = reviewer.fact; decision = Ledger.Join_new_claim writer_sb.fact }
      ; { Ledger.fact = auditor.fact; decision = Ledger.Join_new_claim writer_sb.fact }
      ]
  in
  let claim_id = fst (List.hd (Ledger.claims ledger)) in
  Alcotest.(check (option string)) "multi-Keeper with source-bound is Crystallized"
    (Some "crystallized")
    (Option.map
       (fun (p : Ledger.claim_provenance) -> Ledger.corroboration_stage_to_string p.stage)
       (Ledger.claim_provenance ledger ~claim_id));
  let step1 =
    Ledger.reconcile_detailed ledger
      [ keeper "writer"
      ; keeper "reviewer" ~ordinary:(Context.Available (ordinary [ sb_claim ]))
      ; keeper "auditor" ~ordinary:(Context.Available (ordinary [ sb_claim ]))
      ]
  in
  (match step1.shrank_claims with
   | [ change ] ->
     Alcotest.(check string) "losing source-bound keeps claim_id" claim_id change.provenance.claim_id;
     Alcotest.(check string) "prior_stage records Crystallized" "crystallized"
       (Ledger.corroboration_stage_to_string change.prior_stage);
     Alcotest.(check string) "recomputed stage drops to Consolidated" "consolidated"
       (Ledger.corroboration_stage_to_string change.provenance.stage)
   | _ -> Alcotest.fail "expected one shrank claim after losing source-bound member");
  let step2 =
    Ledger.reconcile_detailed step1.reconciliation.ledger
      [ keeper "writer"
      ; keeper "reviewer"
      ; keeper "auditor" ~ordinary:(Context.Available (ordinary [ sb_claim ]))
      ]
  in
  (match step2.shrank_claims with
   | [ change ] ->
     Alcotest.(check string) "prior_stage records Consolidated" "consolidated"
       (Ledger.corroboration_stage_to_string change.prior_stage);
     Alcotest.(check string) "single surviving keeper drops stage to Observed" "observed"
       (Ledger.corroboration_stage_to_string change.provenance.stage)
   | _ -> Alcotest.fail "expected one shrank claim after dropping to single keeper");
  let step3 =
    Ledger.reconcile_detailed step2.reconciliation.ledger
      [ keeper "writer"; keeper "reviewer"; keeper "auditor" ]
  in
  Alcotest.(check (list string)) "zero remaining members retracts claim" [ claim_id ]
    step3.retracted_claims

let () =
  Alcotest.run "workspace memory ledger"
    [ ( "identity"
      , [ Alcotest.test_case "ordinary identity is the store's memory_id" `Quick
            test_ordinary_identity_is_the_memory_id
        ; Alcotest.test_case "same claim in two files is two facts" `Quick
            test_same_claim_in_two_files_is_two_facts
        ; Alcotest.test_case "fact refs are ordered by Keeper, store, path, then claim" `Quick
            test_fact_refs_are_ordered_by_keeper_store_path_then_claim ] )
    ; ( "codec"
      , [ Alcotest.test_case "round trip is canonical" `Quick test_codec_round_trip_is_canonical
        ; Alcotest.test_case "malformed ledgers are refused" `Quick test_codec_refuses_malformed_ledgers
        ; Alcotest.test_case "missing, corrupt and saved ledgers" `Quick
            test_store_missing_corrupt_and_round_trip ] )
    ; ( "observation"
      , [ Alcotest.test_case "readability is checked on the current ledger" `Quick
            test_readability_checks_the_current_ledger ] )
    ; ( "reconcile"
      , [ Alcotest.test_case "new facts are oldest first" `Quick test_new_facts_are_oldest_first
        ; Alcotest.test_case "unchanged facts are no work" `Quick test_unchanged_facts_are_no_work
        ; Alcotest.test_case "an entry that loses a member goes and its other members are new" `Quick
            test_an_entry_that_loses_a_member_goes_and_its_other_members_are_new
        ; Alcotest.test_case "unavailable store keeps its facts" `Quick
            test_unavailable_store_keeps_its_facts
        ; Alcotest.test_case "corroboration stage recomputes honestly on shrink" `Quick
            test_corroboration_stage_recomputes_on_shrink
        ; Alcotest.test_case "reconciliation cannot overwrite a concurrent change" `Quick
            test_reconciliation_uses_its_own_observation
        ; Alcotest.test_case "a molted fact keeps its support" `Quick
            test_a_molted_fact_keeps_its_support
        ; Alcotest.test_case "a later departure belongs to the same Keeper" `Quick
            test_departures_after_a_cut_are_per_keeper
        ; Alcotest.test_case "the context reads molted facts from the commit log" `Quick
            test_the_context_reads_molted_facts_from_the_commit_log
        ; Alcotest.test_case "a revised fact waits for the curator" `Quick
            test_a_revised_fact_waits_for_the_curator
        ; Alcotest.test_case "a revision waits for its own Keeper" `Quick
            test_a_revision_waits_for_its_own_keeper ] )
    ; ( "apply"
      , [ Alcotest.test_case "selected decisions make one durable ledger" `Quick
            test_selected_decisions_update_one_durable_ledger
        ; Alcotest.test_case "locked update persists atomically" `Quick
            test_update_locked_round_trip
        ; Alcotest.test_case "locked assignments resolve their saved groups" `Quick
            test_locked_assignment_destinations
        ; Alcotest.test_case "a group follows the founding sources and preserves a survivor" `Quick
            test_group_identity_follows_sources_and_never_reuses_a_live_group
        ; Alcotest.test_case "unselected or incomplete answers fail closed" `Quick
            test_apply_refuses_unselected_or_missing_decisions ] )
    ; ( "ordinary absence"
      , [ Alcotest.test_case "identity, deduplication and dispositions" `Quick
            test_ordinary_absence_uses_fact_identity_and_all_dispositions
        ; Alcotest.test_case "original membership differs from reclassification" `Quick
            test_absence_uses_original_ledger_not_reclassification_queue
        ; Alcotest.test_case "unavailable stores preserve partial coverage" `Quick
            test_absence_preserves_unreadable_ordinary_stores ] ) ]
