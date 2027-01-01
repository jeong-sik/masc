module Ledger = Masc.Workspace_memory_ledger
module View = Masc.Workspace_memory_ledger_view
module Diff = Masc.Memory_diff_projection

let require = function Ok value -> value | Error detail -> Alcotest.fail detail

(* A reader who may read every Keeper. *)
let reads_all (_ : string) = true

let ledger ?conflict claims =
  let selected : Ledger.pending_fact list = List.map (fun claim ->
    { Ledger.fact = Ledger.Ordinary { keeper_id = "writer";
        claim_sha256 = Agent_core_sha256.hex claim }; claim }) claims in
  let assignments : Ledger.assignment list =
    match conflict, selected with
    | Some description, first :: rest ->
      { Ledger.fact = first.fact; decision = Ledger.Create_conflict description }
      :: List.map (fun (row : Ledger.pending_fact) ->
           { Ledger.fact = row.fact; decision = Ledger.Join_new_conflict first.fact }) rest
    | None, _ | Some _, [] ->
      List.map (fun (row : Ledger.pending_fact) ->
        { Ledger.fact = row.fact; decision = Ledger.Create_claim row.claim }) selected in
  match Ledger.apply Ledger.empty ~selected assignments with
  | Ok value -> value
  | Error error -> Alcotest.fail (Ledger.apply_error_to_string error)

let with_base f =
  let base_path = Filename.temp_dir "workspace-ledger-view-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () -> f base_path)

let check_summary label expected response =
  let open Yojson.Safe.Util in
  let expected_sha256 = Agent_core_sha256.(digest_string
    (Yojson.Safe.to_string (Ledger.to_json expected)) |> to_hex) in
  Alcotest.(check string) (label ^ " binds its exact content") expected_sha256
    (response |> member "ledger_sha256" |> to_string);
  Alcotest.(check int) (label ^ " counts that same content")
    (List.length (Ledger.dispositions expected))
    (response |> member "classified_count" |> to_int);
  Alcotest.(check (list string)) (label ^ " exposes that snapshot's claims")
    (List.map snd (Ledger.claims expected))
    (response |> member "claims" |> to_list
     |> List.map (fun row -> row |> member "text" |> to_string));
  Alcotest.(check int) (label ^ " groups each member exactly once")
    (List.length (Ledger.dispositions expected))
    (response |> member "claims" |> to_list
     |> List.fold_left (fun count row -> count + (row |> member "members" |> to_list |> List.length)) 0)

let test_atomic_replacement_never_mixes_summary_versions () = with_base (fun base_path ->
  let before = ledger ["Original observation"] in
  let after = ledger ["Replacement observation"; "Another new observation"] in
  Ledger.save ~base_path before |> require;
  View.summary ~reads_keeper:reads_all ~base_path |> require
  |> check_summary "initial summary" before;
  let loads = ref 0 in
  (* The callback runs only after the real descriptor read. This is the
     deterministic interleaving of a concurrent atomic save and the second
     read, without sleeps or a probabilistic scheduling assertion. *)
  let replace_then_load ~base_path =
    incr loads;
    Ledger.save ~base_path after |> require;
    Ledger.load ~base_path in
  (match View.For_testing.summary_with_load ~load:replace_then_load
      ~reads_keeper:reads_all ~base_path with
   | Error detail -> Alcotest.(check string) "concurrent replacement is explicit"
       "workspace ledger changed during the read" detail
   | Ok _ -> Alcotest.fail "summary mixed the old descriptor with replacement contents");
  Alcotest.(check int) "no hidden retry of the changing ledger" 1 !loads;
  (* The reader reports its failure; it must not roll back the writer. An
     ordinary later read can coherently observe the newly committed ledger. *)
  View.summary ~reads_keeper:reads_all ~base_path |> require
  |> check_summary "later summary" after)

let test_summary_does_not_hide_missing_or_corrupt_ledger () = with_base (fun base_path ->
  let missing = View.summary ~reads_keeper:reads_all ~base_path |> require in
  Alcotest.(check string) "missing is explicit" "missing"
    Yojson.Safe.Util.(missing |> member "status" |> to_string);
  Ledger.save ~base_path (ledger ["Retained observation"]) |> require;
  Fs_compat.save_file (Filename.concat (Ledger.directory ~base_path) "ledger.json") "{broken";
  match View.summary ~reads_keeper:reads_all ~base_path with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "a corrupt ledger became a successful empty summary")

let test_deferred_inventory_and_selected_search () = with_base (fun base_path ->
  let database = ledger ["Orchid release freezes require owner approval.";
                         "Walrus tournament standings changed."] in
  Ledger.save ~base_path database |> require;
  let open Yojson.Safe.Util in
  let inventory = View.inventory ~reads_keeper:reads_all ~base_path () |> require in
  Alcotest.(check int) "inventory counts retained claims" 2
    (inventory |> member "claim_count" |> to_int);
  Alcotest.(check bool) "inventory has no claim bodies" true
    (inventory |> member "claims" = `Null);
  let results =
    View.search ~reads_keeper:reads_all ~base_path ~query:"Orchid" ~limit:5 |> require in
  let matches = results |> member "matches" |> to_list in
  Alcotest.(check int) "unrelated context stays deferred" 1 (List.length matches);
  let selected = List.hd matches in
  Alcotest.(check string) "relevant claim retrieved intact"
    "Orchid release freezes require owner approval."
    (selected |> member "text" |> to_string);
  let selected_id = selected |> member "id" |> to_string in
  Alcotest.(check bool) "the ID resolves in this exact ledger" true
    (List.mem_assoc selected_id (Ledger.claims database));
  Alcotest.(check string) "search identifies its source snapshot"
    (inventory |> member "ledger_sha256" |> to_string)
    (results |> member "ledger_sha256" |> to_string);
  let absent =
    View.search ~reads_keeper:reads_all ~base_path ~query:"Cobalt" ~limit:5 |> require in
  Alcotest.(check int) "no match does not enumerate memory" 0
    (absent |> member "matches" |> to_list |> List.length);
  View.summary ~reads_keeper:reads_all ~base_path |> require
  |> check_summary "explicit full index" database)

let test_curator_ledger_reads_its_own_generation_in_an_mvcc_workspace () =
  with_base (fun base_path ->
    let current = ledger ["Curator claim"] in
    Ledger.save ~base_path current |> require;
    let claim = "Independent World Memory claim" in
    let scope = "workspace" in
    let fact_id =
      Masc.World_memory_types.fact_id_of_claim
        ~scope:(match Masc.World_memory_types.scope_of_string scope with
                | Ok s -> s
                | Error e -> Alcotest.fail e)
        ~claim in
    (match
       Masc.World_memory_facts.put ~base_path ~now:100. ~actor:"writer"
         ~fact_id ~claim ~scope ~category:Masc.Keeper_memory_os_types.Fact ~facets:[]
         ~provenance:(Proposed_by { keeper_id = "writer"; source_fact_ids = []; board_threads = [] })
         ~lifecycle:Working
     with
     | Error error -> Alcotest.fail (Masc.World_memory_db.error_to_string error)
     | Ok _ -> ());
    let snapshot = View.resolve_snapshot ~reads_keeper:reads_all ~base_path |> require in
    View.summary_in_snapshot snapshot |> require |> check_summary "resolved curator" current;
    let id = List.hd (Ledger.claims current) |> fst in
    let detail = View.detail_in_snapshot snapshot ~id |> require in
    Alcotest.(check string) "detail returns the same curator claim" "Curator claim"
      Yojson.Safe.Util.(detail |> member "text" |> to_string);
    View.summary ~reads_keeper:reads_all ~base_path |> require
    |> check_summary "curator index" current;
    let inventory = View.inventory ~reads_keeper:reads_all ~base_path () |> require in
    Alcotest.(check string) "curator inventory binds its own generation" (Ledger.sha256 current)
      Yojson.Safe.Util.(inventory |> member "ledger_sha256" |> to_string))

let test_short_queries_remain_retrievable () = with_base (fun base_path ->
  Ledger.save ~base_path (ledger ["배포 전에 승인을 확인한다."; "CI requires the current head.";
                                 "Unrelated orchard observations."]) |> require;
  List.iter (fun query ->
    let result =
      View.search ~reads_keeper:reads_all ~base_path ~query ~limit:5 |> require in
    Alcotest.(check int) (query ^ " is searchable despite trigram length") 1
      Yojson.Safe.Util.(result |> member "matches" |> to_list |> List.length)) ["배포"; "CI"];
  let open Yojson.Safe.Util in
  let found = View.search ~reads_keeper:reads_all ~base_path ~query:"observation" ~limit:5 |> require in
  let row = match found |> member "matches" |> to_list with
    | [row] -> row
    | _ -> Alcotest.fail "the related plural must remain searchable"
  in
  Alcotest.(check string) "the ledger returns the actual claim"
    "Unrelated orchard observations." (row |> member "text" |> to_string);
  Alcotest.(check bool) "an index-only hit cannot establish literal coverage" true
    (member "all_terms_count" found = `Int 0 && member "all_terms_positions" found = `List []
     && member "matched_terms" row = `List []))

let test_index_failure_preserves_matching_without_filler () = with_base (fun base_path ->
  let literal = ["CI deploy requires approval."; "CI deploy happened yesterday."] in
  let all_terms = ["deploy waits for CI approval."; "CI checks gate the deploy."] in
  let database = ledger (literal @ all_terms @
    ["CI unrelated checks."; "Unrelated orchard observations."; "CI deployment ledger."]) in
  Ledger.save ~base_path database |> require;
  let stored = List.map snd (Ledger.claims database) in
  let expected = List.filter (fun text -> List.mem text (literal @ all_terms)) stored in
  let attempts = ref 0 in
  let rank ~query:_ texts =
    incr attempts;
    Alcotest.(check (list string)) "the failing index receives the actual ledger order"
      stored texts;
    Error (Masc.Keeper_memory_search_index.Index_unavailable "fixture: FTS5 unavailable") in
  let open Yojson.Safe.Util in
  let search query limit =
    View.For_testing.search_with_rank ~rank ~reads_keeper:reads_all ~base_path ~query ~limit
    |> require in
  let texts result = result |> member "matches" |> to_list
    |> List.map (fun row -> row |> member "text" |> to_string) in
  let result = search "CI\u{3000}deploy" 10 in
  Alcotest.(check string) "the supplied query stays available" "CI\u{3000}deploy"
    (result |> member "query" |> to_string);
  Alcotest.(check string) "the fallback treats a wide separator as one space" "CI deploy"
    (result |> member "searched_as" |> to_string);
  let indexed = View.search ~reads_keeper:reads_all ~base_path ~query:"CI deploy" ~limit:4 |> require in
  let scored = Masc.Keeper_memory_search_index.rank ~query:"CI deploy" stored |> Result.get_ok in
  Alcotest.(check (list string)) "the page follows the score order across phrase and word matches"
    (List.map (fun (i, _) -> List.nth stored i) (List.take 4 scored)) (texts indexed);
  Alcotest.(check int) "term coverage follows the read scope" (List.length expected)
    (indexed |> member "all_terms_count" |> to_int);
  let longer = View.search ~reads_keeper:reads_all ~base_path ~query:"ci\u{00a0}CI\u{202f}deploy"
      ~limit:10 |> require in
  let partial = longer |> member "matches" |> to_list
      |> List.find (fun row -> row |> member "text" |> to_string = "CI unrelated checks.") in
  Alcotest.(check (list string)) "the Curator reports only the literal term in its claim"
    [ "ci" ] (partial |> member "matched_terms" |> to_list |> List.map to_string);
  let collision = View.search ~reads_keeper:reads_all ~base_path ~query:"CI deploy" ~limit:10
    |> require |> member "matches" |> to_list
    |> List.find (fun hit -> member "text" hit = `String "CI deployment ledger.") in
  Alcotest.(check (list string)) "the longer word cannot turn a partial hit into a complete one"
    ["CI"] (collision |> member "matched_terms" |> to_list |> List.map to_string);
  Alcotest.(check (list string)) "the incomplete scan preserves store order without reranking"
    expected (texts result);
  Alcotest.(check int) "partial and unrelated matches do not fill the result" 4
    (result |> member "total_matches" |> to_int);
  let limited = search "CI deploy" 3 in
  Alcotest.(check (list string)) "the caller limit applies after fallback selection"
    (List.take 3 expected) (texts limited);
  Alcotest.(check int) "total matches remains independent of the result limit" 4
    (limited |> member "total_matches" |> to_int);
  let absent = search "Cobalt" 10 in
  Alcotest.(check bool) "an empty fallback never certifies full ranking coverage" true
    (absent |> member "ranking_unavailable" |> to_bool);
  Alcotest.(check bool) "healthy ranking is distinguishable from a partial scan" false
    (indexed |> member "ranking_unavailable" |> to_bool);
  Alcotest.(check (list string)) "index failure with no lexical matches returns no filler"
    [] (texts absent);
  Alcotest.(check int) "each search exercised actual index failure" 3 !attempts;
  Fs_compat.save_file (Filename.concat (Ledger.directory ~base_path) "ledger.json") "{broken";
  (match View.For_testing.search_with_rank ~rank ~reads_keeper:reads_all ~base_path
      ~query:"CI deploy" ~limit:10 with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "index fallback hid a corrupt authoritative ledger");
  Alcotest.(check int) "corrupt ledger fails before index dispatch" 3 !attempts)

let test_resolved_snapshot_serves_many_ids_without_rereading () = with_base (fun base_path ->
  let database = ledger (List.init 200 (fun i -> Printf.sprintf "Observation %d" i)) in
  Ledger.save ~base_path database |> require;
  let snapshot = View.resolve_snapshot ~reads_keeper:reads_all ~base_path |> require in
  (* Make any hidden disk re-read fail. The caller can still inspect the exact
     snapshot it judged, but a fresh publication check must observe corruption. *)
  Fs_compat.save_file (Filename.concat (Ledger.directory ~base_path) "ledger.json") "{broken";
  List.iter (fun (id,text) ->
    let detail = View.detail_in_snapshot snapshot ~id |> require in
    Alcotest.(check string) "snapshot keeps the selected claim bound to its ID" text
      Yojson.Safe.Util.(detail |> member "text" |> to_string)) (Ledger.claims database);
  match View.resolve_snapshot ~reads_keeper:reads_all ~base_path with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "fresh source resolution hid authoritative corruption")

let test_inventory_representation () = with_base (fun base_path ->
  let open Yojson.Safe.Util in
  let inventory () =
    View.inventory ~now:1794037335.0 ~reads_keeper:reads_all ~base_path () in
  let missing = inventory () |> require in
  Alcotest.(check string) "missing schema" "workspace.memory.inventory.v1"
    (missing |> member "schema" |> to_string);
  Alcotest.(check string) "missing status" "missing"
    (missing |> member "status" |> to_string);
  Alcotest.(check string) "unread Keeper discovery is not an empty inventory" "unavailable"
    (missing |> member "ordinary_absence" |> member "status" |> to_string);
  Fs_compat.mkdir_p (Config_dir_resolver.keepers_dir_for_base_path ~base_path);
  let empty = inventory () |> require in
  Alcotest.(check string) "an existing empty Keeper directory is fully observed" "complete"
    (empty |> member "ordinary_absence" |> member "status" |> to_string);
  Alcotest.(check int) "an observed empty workspace has no absent facts" 0
    (empty |> member "ordinary_absence" |> member "absent" |> to_int);
  Alcotest.(check (list string)) "missing has no other keys"
    ["generated_at"; "ordinary_absence"; "schema"; "status"]
    (match missing with `Assoc fields -> List.sort String.compare (List.map fst fields) | _ -> []);
  let database = ledger ["First claim"; "Second claim"] in
  Ledger.save ~base_path database |> require;
  let available = inventory () |> require in
  Alcotest.(check string) "available schema" "workspace.memory.inventory.v1"
    (available |> member "schema" |> to_string);
  Alcotest.(check string) "available status" "available"
    (available |> member "status" |> to_string);
  Alcotest.(check int) "claim count" 2
    (available |> member "claim_count" |> to_int);
  Alcotest.(check int) "excluded count" 0
    (available |> member "excluded_count" |> to_int);
  Fs_compat.save_file (Filename.concat (Ledger.directory ~base_path) "ledger.json") "{broken";
  match inventory () with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "corrupt ledger answered successful inventory")

let test_missing_workspace_is_not_a_missing_ledger () = with_base (fun base_path ->
  let missing_base = Filename.concat base_path "absent" in
  let expected = match Ledger.load ~base_path:missing_base with
    | Error detail -> detail
    | Ok _ -> Alcotest.fail "load accepted a nonexistent workspace" in
  List.iter (fun (view, read) ->
    match read ~base_path:missing_base with
    | Error detail -> Alcotest.(check string) (view ^ " retains the workspace error") expected detail
    | Ok _ -> Alcotest.fail (view ^ " fabricated a missing ledger in an invalid workspace"))
    [ "inventory", (fun ~base_path -> View.inventory ~reads_keeper:reads_all ~base_path ())
    ; "index", View.summary ~reads_keeper:reads_all ];
  Alcotest.(check bool) "read requests do not create the missing workspace" false
    (Sys.file_exists missing_base))

(* Each sentence is one nobody else would write, so finding it in an answer
   tells whose memory the answer holds. *)
let writer_sentence = "Gantry seven opens at dawn."
let other_sentence = "Basalt ledgers sleep under the pier."
let joint_sentence = "Harbour lamps are lit by both crews."
let conflict_sentence = "The crews disagree about the tide gate."
let exclusion_sentence = "Quarry gossip of one crew."

(* The memory of the Keepers "writer" and "other": a claim of each, a claim and
   a conflict that rest on both, and a fact of the other the Curator left out. *)
let ledger_of_two_keepers () =
  let source keeper_id claim : Ledger.pending_fact =
    { Ledger.fact = Ledger.Ordinary { keeper_id;
         claim_sha256 = Agent_core_sha256.hex claim }; claim } in
  let lamp = source "writer" "The writer lit a lamp." in
  let gate = source "writer" "The gate closes at nine." in
  let rows =
    [ source "writer" writer_sentence, Ledger.Create_claim writer_sentence
    ; lamp, Ledger.Create_claim joint_sentence
    ; source "other" "The other lit a lamp.", Ledger.Join_new_claim lamp.fact
    ; source "other" other_sentence, Ledger.Create_claim other_sentence
    ; gate, Ledger.Create_conflict conflict_sentence
    ; source "other" "The gate closes at ten.", Ledger.Join_new_conflict gate.fact
    ; source "other" "The quarry is haunted.", Ledger.Exclude exclusion_sentence ] in
  let assignments : Ledger.assignment list =
    List.map (fun ((row : Ledger.pending_fact), decision) ->
      { Ledger.fact = row.fact; decision }) rows in
  Ledger.apply Ledger.empty ~selected:(List.map fst rows) assignments
  |> Result.map_error Ledger.apply_error_to_string |> require

let test_a_ledger_read_is_cut_for_its_reader () = with_base (fun base_path ->
  let open Yojson.Safe.Util in
  let value = ledger_of_two_keepers () in
  Ledger.save ~base_path value |> require;
  let id_of text entries =
    List.find (fun (_, entry) -> String.equal entry text) entries |> fst in
  let withheld_ids =
    [ id_of other_sentence (Ledger.claims value)
    ; id_of joint_sentence (Ledger.claims value)
    ; id_of conflict_sentence (Ledger.conflicts value) ] in
  let detail reads_keeper id = View.detail ~reads_keeper ~base_path ~id |> require in
  let inventory reads_keeper = View.inventory ~reads_keeper ~base_path () |> require in
  let answers reads_keeper =
    let search query = View.search ~reads_keeper ~base_path ~query ~limit:10 |> require in
    let view = View.observe ~base_path |> require |> View.for_reader ~reads_keeper in
    [ View.view_to_json view
    ; View.summary ~reads_keeper ~base_path |> require
    ; inventory reads_keeper ]
    @ List.map search ["pier"; "lamps"; "gate"]
    @ List.map (detail reads_keeper) withheld_ids
    |> List.map Yojson.Safe.to_string |> String.concat "\n" in
  let reads_writer = String.equal "writer" in
  let view = View.observe ~base_path |> require in
  let visible = View.for_reader ~reads_keeper:reads_writer view in
  Alcotest.(check bool) "no partial conflict when a Keeper is withheld" true
    (View.entries Conflict visible = []);
  let conflict = match View.entries Conflict view with
    | [ entry ] -> entry
    | _ -> Alcotest.fail "expected the curator's group" in
  let summary = View.summary ~reads_keeper:reads_all ~base_path |> require in
  let refs = List.map (fun (row : View.fact_row) -> Ledger.fact_ref_to_json row.fact) conflict.members in
  let rows = summary |> member "conflicts" |> to_list |> List.hd |> member "members" |> to_list in
  Alcotest.(check int) "both assigned facts" 2 (List.length refs);
  Alcotest.(check bool) "summary carries only references, in the same order" true (rows = refs);
  let snapshot = View.resolve_snapshot ~reads_keeper:reads_all ~base_path |> require in
  let detail_rows = View.detail_in_snapshot snapshot ~id:conflict.id |> require |> member "members" |> to_list in
  let identities = List.map (fun row ->
      `Assoc (to_assoc row |> List.remove_assoc "source_state" |> List.remove_assoc "current_claim")) detail_rows in
  Alcotest.(check bool) "detail and grouped reads carry the same members" true (identities = refs);
  let cut = answers reads_writer and whole = answers reads_all in
  List.iter (fun sentence ->
    Alcotest.(check (pair bool bool)) (sentence ^ " is told to a reader of both Keepers alone")
      (true, false)
      (String_util.contains_substring whole sentence, String_util.contains_substring cut sentence))
    [ other_sentence; joint_sentence; conflict_sentence; exclusion_sentence ];
  Alcotest.(check bool) "a reader keeps what its own Keeper remembers" true
    (String_util.contains_substring cut writer_sentence);
  let shown = inventory reads_writer in
  let count field = shown |> member field |> to_int in
  (match Ledger.observe ~reads_keeper:reads_writer ~base_path with
   | Ledger.Available row ->
     Alcotest.(check string) "the turn and tool identify the same visible ledger"
       (shown |> member "ledger_sha256" |> to_string) row.ledger_sha256;
     Alcotest.(check bool) "discovery identifies the Curator source" true
       (row.source = Ledger.Curator_ledger);
     Alcotest.(check (pair int int)) "hidden members do not change discovery counts"
       (count "claim_count", count "conflict_count")
       (row.claim_count, row.conflict_count)
   | Ledger.Missing -> Alcotest.fail "the saved ledger was not observed"
   | Ledger.Unavailable detail -> Alcotest.fail detail);
  Alcotest.(check (list int)) "claims, conflicts, exclusions and facts count what is shown"
    [1; 0; 0; 1]
    (List.map count ["claim_count"; "conflict_count"; "excluded_count"; "classified_count"]);
  let but_for_its_id answer = to_assoc answer |> List.remove_assoc "id" in
  let unknown = detail reads_all "an-id-nobody-has" |> but_for_its_id in
  List.iter (fun id ->
    Alcotest.(check bool) "a withheld id answers like an id nobody has" true
      (but_for_its_id (detail reads_writer id) = unknown)) withheld_ids)

module World = Masc.World_memory_types

let require_world value = Result.map_error Masc.World_memory_db.error_to_string value |> require

let world_write ?(proposers = ["writer"]) ~base_path ~fact_id ~scope ~now ~actor claim =
  let proposal keeper_id : World.proposal = { keeper_id; source_fact_ids = []; board_threads = [] } in
  let provenance = match List.map proposal proposers with
    | [ only ] -> World.Proposed_by only
    | ([] | _ :: _ :: _) as several -> World.Proposed_by_keepers several in
  Masc.World_memory_facts.put ~base_path ~fact_id ~scope ~now ~actor ~claim ~category:Fact
    ~facets:[] ~provenance ~lifecycle:Working
  |> require_world

let capture (fact : World.world_fact) : Masc.World_memory_fact_history.captured =
  { fact_id = fact.fact_id; revision = fact.revision; updated_seq = fact.updated_seq; claim = fact.claim }

let history ~base_path (fact : World.world_fact) =
  match Masc.World_memory_fact_history.read ~base_path [capture fact] |> require_world with
  | [ result ] -> result
  | _ -> Alcotest.fail "the batch changed the requested cardinality"

let require_history = function
  | Some history -> history
  | None -> Alcotest.fail "the captured World fact history is missing"

let change_history_fixture ~base_path sql =
  let module Sqlite = Masc_sqlite3.Sqlite3 in
  let db = Sqlite.db_open (Masc.World_memory_db.db_path ~base_path) in
  Fun.protect ~finally:(fun () -> ignore (Sqlite.db_close db : bool)) (fun () ->
    let rc = Sqlite.exec db sql in
    if not (Sqlite.Rc.is_success rc) then Alcotest.fail (Sqlite.errmsg db))

let test_world_history_outlives_the_log () = with_base (fun base_path ->
  let scope = "workspace" in
  let claim = "first known release rule" in
  let fact_id = World.fact_id_of_claim ~scope:(World.scope_of_string scope |> require) ~claim in
  let first = world_write ~base_path ~fact_id ~scope ~now:20. ~actor:"librarian:opaque" claim in
  change_history_fixture ~base_path
    (Printf.sprintf "UPDATE world_meta SET next_seq = %d;"
       (Masc.World_memory_change_log.max_rows + 30));
  let revised =
    world_write ~base_path ~fact_id ~scope ~now:10. ~actor:"operator" "updated release rule" in
  let retired =
    Masc.World_memory_facts.transition ~base_path ~now:30. ~actor:"operator" ~fact_id
      ~to_lifecycle:Molted ~reason:"obsolete" |> require_world
  in
  let log, _ =
    Masc.World_memory_changes.read_log ~reads_keeper:reads_all ~base_path ~since_seq:0 ~limit:10
    |> require_world in
  Alcotest.(check (list int)) "the bounded log dropped the first change"
    [revised.updated_seq; retired.updated_seq]
    (List.map (fun (event : World.change_event) -> event.seq) log);
  let result = history ~base_path first |> require_history in
  Alcotest.(check bool) "the first version still proves a complete chronology" true
    (result.complete && result.captured.seq = first.updated_seq && result.captured.claim = claim
     && result.captured.writer = None);
  Alcotest.(check (list int)) "ledger order wins over decreasing timestamps"
    [first.updated_seq; revised.updated_seq; retired.updated_seq]
    (List.map (fun (event : Masc.World_memory_fact_history.event) -> event.seq) result.events);
  Alcotest.(check bool) "revision bodies and lifecycle actions are exact" true
    (List.map (fun (event : Masc.World_memory_fact_history.event) -> event.claim, event.action)
       result.events
     = [first.claim, Recorded; revised.claim, Revised; retired.claim, Retracted]);
  let valid = capture first in
  let wrong = { valid with claim = "text from another version" } in
  let queried = Masc.World_memory_fact_history.read ~base_path [wrong; valid; capture revised]
    |> require_world in
  Alcotest.(check bool) "each batch request proves its own identity and revision" true
    (match queried with
     | [None; Some first; Some second] -> first.captured.claim = claim && second.captured.claim = revised.claim
     | _ -> false))

let test_world_exact_history_uses_public_visibility_at_write_and_read () = with_base (fun base_path ->
  let scope = "workspace" and claim = "published observation" in
  let fact_id =
    World.fact_id_of_claim
      ~scope:(match World.scope_of_string scope with
              | Ok s -> s
              | Error e -> Alcotest.fail e)
      ~claim in
  let write ~scope now = world_write ~base_path ~fact_id ~scope ~now ~actor:"writer" in
  let first = write ~scope 1. claim in
  change_history_fixture ~base_path
    {|CREATE TRIGGER forbid_private_archive BEFORE INSERT ON world_fact_history
      WHEN NEW.scope <> 'workspace' OR NEW.previous_scope LIKE 'keeper:%'
      BEGIN SELECT RAISE(ABORT, 'private event inserted in permanent history'); END;|};
  let private_fact = write ~scope:"keeper:writer" 2. "private observation" in
  Alcotest.(check bool) "a currently private fact hides its old public version" true
    (Option.is_none (history ~base_path first));
  let republished = write ~scope 3. "transition out of private observation" in
  let last = write ~scope 4. "latest public observation" in
  let result = history ~base_path first |> require_history in
  Alcotest.(check bool) "private rows and transitions out of private are excluded" true
    (not result.complete
     && List.map (fun (event : Masc.World_memory_fact_history.event) -> event.claim) result.events
        = [first.claim; last.claim]);
  let captures = List.map capture [private_fact; republished] in
  Alcotest.(check bool) "current public visibility cannot prove the private-era captures" true
    (Masc.World_memory_fact_history.read ~base_path captures |> require_world = [None; None]))

(* The owner in a stored scope was a Keeper's name when the row was written.
   The rule for those names has refused more of them since. *)
let test_a_private_fact_of_a_refused_name_fails_no_read () = with_base (fun base_path ->
  let write ~scope now claim =
    let fact_id = World.fact_id_of_claim ~scope:(World.scope_of_string scope |> require) ~claim in
    world_write ~base_path ~fact_id ~scope ~now ~actor:"writer" claim in
  let shared = write ~scope:"workspace" 1. "what everybody may read" in
  let own = write ~scope:"keeper:writer" 2. "what one Keeper may read" in
  let refused = "keeper:docker" in
  Alcotest.(check bool) "no new fact names this owner" true
    (Result.is_error (World.scope_of_string refused));
  change_history_fixture ~base_path
    (Printf.sprintf "UPDATE world_facts SET scope = '%s' WHERE fact_id = '%s';" refused own.fact_id);
  let { Masc.World_memory_snapshot.facts; _ } =
    Masc.World_memory_snapshot.read ~base_path () |> require_world in
  let ids keep = List.filter_map (fun (fact : World.world_fact) ->
    if keep fact.scope then Some fact.fact_id else None) facts in
  Alcotest.(check (list string)) "the shared fact is read and shared" [ shared.fact_id ]
    (ids (fun scope -> not (World.is_private_scope scope)));
  Alcotest.(check (list string)) "the other stays private" [ own.fact_id ]
    (ids World.is_private_scope);
  Alcotest.(check bool) "the check before an upgrade refuses no row" true
    (List.for_all (fun (_, verdict) -> Result.is_ok verdict)
       (Masc.World_memory_rows.check ~base_path |> require_world)))

let test_world_update_and_history_share_one_transaction () = with_base (fun base_path ->
  let scope = "workspace" and claim = "committed observation" in
  let fact_id =
    World.fact_id_of_claim
      ~scope:(match World.scope_of_string scope with
              | Ok s -> s
              | Error e -> Alcotest.fail e)
      ~claim in
  let first = world_write ~base_path ~fact_id ~scope ~now:1. ~actor:"writer" claim in
  change_history_fixture ~base_path
    {|CREATE TRIGGER unavailable_archive BEFORE INSERT ON world_fact_history
      BEGIN SELECT RAISE(ABORT, 'archive write unavailable'); END;|};
  let revision =
    Masc.World_memory_facts.transition ~base_path ~now:2. ~actor:"writer" ~fact_id
      ~to_lifecycle:Canonical ~reason:"verified" in
  Alcotest.(check bool) "an archive failure fails the World update" true (Result.is_error revision);
  let history = history ~base_path first |> require_history in
  let current =
    Masc.World_memory_snapshot.read_fact_with_edges ~reads_fact:(Fun.const true) ~base_path ~fact_id ()
    |> require_world in
  Alcotest.(check bool) "the fact and its complete chronology remain at the committed revision" true
    (history.complete && history.events = [history.captured] &&
     match current with
     | Some (fact, _) -> fact = first
     | None -> false))

let test_world_history_ends_and_writer_are_retained () = with_base (fun base_path ->
  let scope = "workspace" in
  let module Lifecycle = Masc.Librarian_lifecycle in
  let module Digest = Agent_core.Checkpoint_objects in
  let memory_id = "sha256:" ^ String.make 64 'a' in
  let question_id =
    match Masc.Librarian_question_id.of_halves ~front:(String.make 32 'c') ~back:(String.make 32 'd') with
    | Some id -> id
    | None -> Alcotest.fail "invalid question ID fixture" in
  let receipt : Lifecycle.world_promotion_receipt =
    { question_id; snapshot_sha256 = Digest.digest_of_bytes "snapshot"; snapshot_revision = 8
    ; journal_seq = 9; journal_basis = Digest.digest_of_bytes "basis"
    ; journal_after = Digest.digest_of_bytes "after"; effect_index = 0; board_threads = None
    ; sources =
        [{ memory_id; fact_version = "sha256:" ^ String.make 64 'b'; turn_refs = []; formation = None }]
    } in
  let promotion : Masc.Librarian_lifecycle.world_promotion =
    { source_fact_ids = [memory_id]; claim = "shared observation"
    ; category = Fact; facets = []; scope; replaces = []; receipt = Some receipt } in
  let promote ~now promotion =
    match Masc.World_memory_promotion.apply ~base_path ~now ~keeper_id:"writer"
            ~shared_claim:(fun ~keeper_id:_ ~source_fact_ids:_ -> None) [promotion]
          |> require_world with
    | { upserted_facts = [fact]; _ } -> fact
    | _ -> Alcotest.fail "the Librarian promotion did not return exactly one fact" in
  let created = promote ~now:1. promotion in
  let repeated =
    promote ~now:1.5 { promotion with receipt = Some { receipt with journal_seq = 10 } } in
  Alcotest.(check bool) "a no-op preserves the public version" true
    (repeated.updated_seq = created.updated_seq && repeated.revision = created.revision);
  let different =
    promote ~now:1.75
      { promotion with claim = "another public observation";
        source_fact_ids = ["sha256:" ^ String.make 64 'd'] } in
  let updates = List.init 30 (fun i ->
    world_write ~base_path ~fact_id:created.fact_id ~scope ~now:(Float.of_int (i + 2))
      ~actor:"librarian:opaque" (Printf.sprintf "shared revision %d" i)) in
  let focus = List.nth updates 15 in
  let latest = List.nth updates 29 in
  let result = history ~base_path focus |> require_history in
  let first = List.hd result.events in
  Alcotest.(check bool) "bounded histories retain both known endpoints around the capture" true
    (not result.complete && first.seq = created.updated_seq && result.captured.seq = focus.updated_seq
     && List.exists (fun (event : Masc.World_memory_fact_history.event) -> event.seq = latest.updated_seq) result.events);
  Alcotest.(check bool) "only an explicit promotion names a Keeper writer" true
    (first.writer = Some (Librarian_promotion { keeper_id = "writer" })
     && result.captured.writer = None);
  Alcotest.(check bool) "only the committed promotion records private source coordinates" true
    (first.promotion_source_recorded && not result.captured.promotion_source_recorded);
  let read_source ~can_read_source fact ~event_seq =
    Masc.World_memory_fact_history.read_promotion_source ~base_path fact ~event_seq ~can_read_source
    |> require_world in
  let granted = String.equal "writer" in
  let fact = capture focus in
  Alcotest.(check bool) "the permission gate returns the original private receipt" true
    (read_source ~can_read_source:granted fact ~event_seq:created.updated_seq = Some ("writer", receipt));
  let different_history = history ~base_path different |> require_history in
  Alcotest.(check bool) "an inconsistent receipt does not invalidate the promotion or record a source" true
    (different_history.captured.writer = Some (Librarian_promotion { keeper_id = "writer" })
     && not different_history.captured.promotion_source_recorded
     && read_source ~can_read_source:granted (capture different) ~event_seq:different.updated_seq = None);
  Alcotest.(check bool) "permission, exact capture and selected public promotion are each required" true
    (read_source ~can_read_source:(Fun.const false) fact ~event_seq:created.updated_seq = None
     && read_source ~can_read_source:granted { fact with revision = fact.revision + 1 }
          ~event_seq:created.updated_seq = None
     && read_source ~can_read_source:granted fact ~event_seq:different.updated_seq = None
     && read_source ~can_read_source:granted fact ~event_seq:latest.updated_seq = None))

(* An unreadable path must not read as an empty world. *)
let test_missing_world_facts_cannot_displace_the_curator () =
  with_base (fun base_path ->
    let value = ledger [ "Retain the existing workspace" ] in
    Ledger.save ~base_path value |> require;
    let check_absent = function
      | Error (Masc.World_memory_db.Invalid_state _) ->
        Alcotest.(check bool) "no World store was created" true
          (Masc.World_memory_db.presence ~base_path = Absent);
        Alcotest.(check bool) "no database file" false
          (Sys.file_exists (Masc.World_memory_db.db_path ~base_path));
        Alcotest.(check bool) "the Curator remains selected" true
          (Ledger.read_source ~base_path = Ok Curator_ledger)
      | Ok _ | Error (Db_unavailable _) -> Alcotest.fail "expected a missing fact"
    in
    let actor = "writer" and reason = "correction" and now = 100. in
    Masc.World_memory_facts.add_edge ~base_path ~now ~actor ~from_fact_id:"a" ~to_fact_id:"b"
      ~kind:Refines ~reason |> check_absent;
    Masc.World_memory_facts.transition ~base_path ~now ~actor ~fact_id:"a"
      ~to_lifecycle:Molted ~reason |> check_absent;
    View.summary ~reads_keeper:reads_all ~base_path |> require
    |> check_summary "unchanged curator" value)
;;

let test_invalid_first_write_keeps_the_curator () =
  with_base (fun base_path ->
    let value = ledger [ "Keep the classified value" ] in
    Ledger.save ~base_path value |> require;
    let invalid label = function
      | Error (Masc.World_memory_db.Invalid_state _) ->
        Alcotest.(check bool) label true
          (Ledger.read_source ~base_path = Ok Curator_ledger
           && not (Sys.file_exists (Masc.World_memory_db.db_path ~base_path)))
      | Ok _ | Error (Db_unavailable _) -> Alcotest.fail (label ^ " should reject the request")
    in
    let proposal : World.proposal = { keeper_id = "writer"; source_fact_ids = []; board_threads = [] } in
    let fact ?(now = 100.) ?(actor = "writer") claim provenance =
      Masc.World_memory_facts.put ~base_path ~now ~actor
        ~fact_id:"wf-one" ~claim ~scope:"workspace" ~category:Fact ~facets:[]
        ~provenance ~lifecycle:Working
    in
    invalid "empty claim" (fact " " (Proposed_by proposal));
    let second = { proposal with keeper_id = "writer-b" } in
    List.iter
      (fun proposals ->
         let provenance = World.Proposed_by_keepers proposals in
         invalid "invalid proposers" (fact "first" provenance))
      [ []; [proposal]; [proposal; proposal]; [second; proposal]; [proposal; second; second] ];
    let promo scope claim : Masc.Librarian_lifecycle.world_promotion =
      { scope; claim; category = Fact; facets = []; source_fact_ids = []; replaces = []; receipt = None }
    in
    let submit ?(now = 100.) ?(keeper_id = "writer") items =
      Masc.World_memory_promotion.apply ~base_path ~now ~keeper_id
        ~shared_claim:(fun ~keeper_id:_ ~source_fact_ids:_ ->
          Alcotest.fail "a rejected batch began matching shared claims")
        items
    in
    List.iter (fun now ->
      invalid "invalid fact clock" (fact ~now "first" (Proposed_by proposal));
      invalid "invalid batch clock" (submit ~now [promo "workspace" "valid"]);
      invalid "invalid commit clock" (Masc.World_memory_digest.commit ~base_path ~now ~actor:"writer" ()))
      [ Float.nan; Float.infinity; Float.neg_infinity ];
    List.iter (fun keeper_id ->
      invalid "invalid proposer" (fact "valid" (Proposed_by { proposal with keeper_id }));
      invalid "invalid batch writer" (submit ~keeper_id [promo "workspace" "valid"]))
      [ ""; "Writer" ];
    invalid "malformed actor" (fact ~actor:"\xff" "valid" (Proposed_by proposal));
    invalid "malformed fact" (fact "malformed\xff" (Proposed_by proposal));
    invalid "malformed batch" (submit [promo "workspace" "malformed\xff"]);
    invalid "empty promotion batch" (submit []);
    invalid "second claim" (submit [promo "workspace" "valid"; promo "workspace" " "]);
    invalid "wrong private owner" (submit [promo "keeper:other" "private"]);
    View.summary ~reads_keeper:reads_all ~base_path |> require
    |> check_summary "kept all existing claims" value)
;;

let test_world_database_presence_tells_unreadable_from_absent () =
  with_base (fun base_path ->
    let presence () =
      match Masc.World_memory_db.presence ~base_path with
      | Absent -> "absent"
      | Present -> "present"
      | Unreadable _ -> "unreadable"
    in
    let fold () =
      Masc.World_memory_promotion.fold ~base_path ~now:100.
        ~sources:(Masc.World_memory_sources.of_ledger Masc.Workspace_memory_ledger.empty)
    in
    Alcotest.(check bool) "no fold before the first write" true (fold () = Ok ([], false));
    Alcotest.(check string) "fold creates no database" "absent" (presence ());
    let db = Masc.World_memory_db.db_path ~base_path in
    let parent = Filename.dirname db in
    close_out (open_out parent);
    Alcotest.(check string) "invalid parent" "unreadable" (presence ());
    Alcotest.(check bool) "blocked fold is not reported as a no-op" true (Result.is_error (fold ()));
    (match Masc.World_memory_snapshot.read ~base_path () with
     | Error (Db_unavailable _) -> ()
     | Error _ | Ok _ -> Alcotest.fail "blocked world read became an empty snapshot");
    Sys.remove parent;
    Sys.mkdir (Filename.dirname db) 0o755;
    close_out (open_out db);
    Alcotest.(check string) "a database nothing was written to" "absent" (presence ());
    Sys.remove db;
    let claim = "Presence claim" in
    let scope = "workspace" in
    let fact_id =
      Masc.World_memory_types.fact_id_of_claim
        ~scope:(match Masc.World_memory_types.scope_of_string scope with
                | Ok s -> s
                | Error e -> Alcotest.fail e)
        ~claim in
    (match
       Masc.World_memory_facts.put ~base_path ~now:100. ~actor:"writer"
         ~fact_id ~claim ~scope ~category:Masc.Keeper_memory_os_types.Fact ~facets:[]
         ~provenance:(Proposed_by { keeper_id = "writer"; source_fact_ids = []; board_threads = [] })
         ~lifecycle:Working
     with
     | Error error -> Alcotest.fail (Masc.World_memory_db.error_to_string error)
     | Ok _ -> ());
    Alcotest.(check string) "a written database" "present" (presence ());
    Alcotest.(check int) "world_memory db is owner-only" 0o600
      ((Unix.stat db).Unix.st_perm land 0o777);
    List.iter
      (fun suffix -> if Sys.file_exists (db ^ suffix) then Sys.remove (db ^ suffix))
      [ ""; "-wal"; "-shm"; "-journal" ];
    Sys.mkdir db 0o755;
    Alcotest.(check string) "a folder where the database should be" "unreadable"
      (presence ());
    Alcotest.(check bool) "an unreadable database cannot select a replacement" true
      (Result.is_error (Ledger.read_source ~base_path)))

let world_diff ~base_path ?(now = 1000.) ?(reads_keeper = reads_all) range =
  Diff.read_world ~now ~reads_keeper ~config:(Masc.Workspace.default_config base_path) ~range ()

(* An absent database is a history without changes. One that cannot be read is a
   failure, never an empty history. *)
let test_world_diff_answers_by_database_state () = with_base @@ fun base_path ->
  Sys.mkdir (Filename.concat base_path ".masc") 0o755;
  let read () = world_diff ~base_path (Range_window Window_24h) in
  let empty = read () |> require in
  Alcotest.(check int) "no change observed" 0 empty.observed_rev;
  Alcotest.(check bool) "nothing changed" true (List.is_empty empty.changes);
  let check_unreadable why =
    Alcotest.(check bool) why true (Result.is_error (read ())) in
  Sys.mkdir (Masc.World_memory_db.db_path ~base_path) 0o755;
  check_unreadable "a folder where the database should be";
  Sys.rmdir (Masc.World_memory_db.db_path ~base_path);
  change_history_fixture ~base_path "CREATE TABLE unrelated(id INTEGER)";
  check_unreadable "a database without the World tables"

let world_changes ~base_path ?now ?reads_keeper range =
  world_diff ~base_path ?now ?reads_keeper range |> require

(* All that a World diff says, with the heat it reads only when asked. *)
let all_of (diff : Diff.world_diff) =
  ( diff.observed_rev
  , diff.range
  , diff.total_claims_now
  , diff.retrieval_heat ()
  , diff.missing_evidence
  , diff.retained_from_seq
  , diff.changes )

let check_endpoint name expected (diff : Diff.world_diff) =
  Alcotest.(check (option int)) name expected diff.range.end_total

let claims_changed kind (diff : Diff.world_diff) =
  List.length
    (List.filter
       (function
         | Diff.World_claim change -> change.kind = kind
         | World_edge _ | World_index _ -> false)
       diff.changes)

let change_dates (diff : Diff.world_diff) =
  List.map
    (function
      | Diff.World_claim change -> change.recorded_at
      | World_edge change -> change.recorded_at
      | World_index change -> change.recorded_at)
    diff.changes

let world_range a b : Diff.diff_range =
  Range_revs {from_rev = a; to_rev = Some b}

let publish ~base_path ?proposers ?(scope = "workspace") now claim =
  let fact_id = World.fact_id_of_claim ~scope:(World.scope_of_string scope |> require) ~claim in
  world_write ?proposers ~base_path ~fact_id ~scope ~now ~actor:"writer" claim

let memory_for_turn config =
  (Masc.Keeper_turn_shared_inputs.observe ~config ~keeper_name:"writer" ()).workspace_memory

let test_keeper_sees_only_shared_active_conflicts () = with_base @@ fun base_path ->
  let module V = Masc.World_memory_view in
  let curator = ledger ~conflict:"unrelated disagreement"
      ["Open on Fridays"; "Closed on Fridays"] in
  Ledger.save ~base_path curator |> require;
  let config = Masc.Workspace.default_config base_path in
  let check_counts label ~claims ~conflicts =
    (match memory_for_turn config with
     | Ledger.Available observation ->
       Alcotest.(check int) (label ^ " in the turn") conflicts observation.conflict_count;
       Alcotest.(check int) (label ^ " shared claims") claims observation.claim_count
     | Ledger.Missing -> Alcotest.fail "the turn lost the World database"
     | Ledger.Unavailable detail -> Alcotest.fail detail);
    let reads_keeper = Masc.Keeper_access.reads_in_turn_of "writer" in
    match V.read ~reads_keeper ~base_path |> require_world with
    | V.Missing -> Alcotest.fail "the GraphQL view lost the World database"
    | V.Available view ->
      Alcotest.(check int) (label ^ " in the GraphQL view") conflicts
        (List.length
           (List.filter (fun (edge : World.world_edge) -> edge.kind = World.Contradicts) view.edges))
  in
  let edge now (source : World.world_fact) kind (target : World.world_fact) =
    Masc.World_memory_facts.add_edge ~base_path ~now ~actor:"writer" ~kind ~reason:"source comparison"
      ~from_fact_id:source.fact_id ~to_fact_id:target.fact_id
    |> require_world |> ignore
  in
  let retire now (fact : World.world_fact) to_lifecycle =
    Masc.World_memory_facts.transition ~base_path ~now ~actor:"writer"
      ~fact_id:fact.fact_id ~to_lifecycle ~reason:"no longer current"
    |> require_world |> ignore
  in
  let morning = publish ~base_path 1. "Opens at nine" in
  let afternoon = publish ~base_path 2. "Opens at noon" in
  let evening = publish ~base_path 3. "Opens at six" in
  let private_fact = publish ~base_path ~scope:"keeper:writer" 4. "Personal note" in
  check_counts "the Curator's group is separate" ~claims:3 ~conflicts:0;
  edge 5. private_fact World.Contradicts morning;
  edge 6. afternoon World.Contradicts private_fact;
  edge 7. morning World.Refines afternoon;
  edge 8. evening World.Supersedes afternoon;
  check_counts "private endpoints and other edge kinds" ~claims:3 ~conflicts:0;
  edge 9. morning World.Contradicts afternoon;
  check_counts "one public contradiction" ~claims:3 ~conflicts:1;
  edge 10. evening World.Contradicts morning;
  check_counts "two public contradictions" ~claims:3 ~conflicts:2;
  retire 11. evening World.Superseded;
  check_counts "retired source" ~claims:2 ~conflicts:1;
  retire 12. afternoon World.Molted;
  check_counts "retired target" ~claims:1 ~conflicts:0;
  let persisted = Ledger.load ~base_path |> require in
  Alcotest.(check int) "the Curator retains its own conflict" 1
    (List.length (Ledger.conflicts persisted))

let test_keeper_distinguishes_no_store_from_unreadable () = with_base @@ fun base_path ->
  let db = Masc.World_memory_db.db_path ~base_path in
  Fs_compat.mkdir_p (Filename.dirname db);
  let config = Masc.Workspace.default_config base_path in
  (match memory_for_turn config with
   | Ledger.Missing -> ()
   | Ledger.Unavailable _ | Ledger.Available _ -> Alcotest.fail "expected missing memory");
  Ledger.save ~base_path (ledger ["Curator claim"]) |> require;
  Sys.mkdir db 0o755;
  match memory_for_turn config with
  | Ledger.Unavailable _ -> ()
  | Ledger.Available _ | Ledger.Missing ->
    Alcotest.fail "a blocked World database became a usable count or an absent store"

let test_world_view_rechecks_other_connections () = with_base @@ fun base_path ->
  let module V = Masc.World_memory_view in
  let read () =
    match V.read ~reads_keeper:reads_all ~base_path |> require_world with
    | V.Available v -> v
    | V.Missing -> Alcotest.fail "the existing database was lost"
  in
  let cached = Masc.World_memory_changes.history_reader () in
  let whole () =
    match cached ~base_path |> require_world with
    | Some history -> history
    | None -> Alcotest.fail "the existing database was lost"
  in
  let first = publish ~base_path 101. "public" in
  let original = whole () in
  Alcotest.(check bool) "same snapshot on a warm read" true (original == whole ());
  let second = publish ~base_path ~scope:"keeper:writer" 102. "personal" in
  let refreshed = whole () in
  Alcotest.(check bool) "cache invalidated on external commit" false (original == refreshed);
  (match snd refreshed with
   | Ok log ->
     Alcotest.(check int) "the whole log holds the new change" second.updated_seq
       (Masc.World_memory_change_log.head log)
   | Error err -> Alcotest.fail (Masc.World_memory_db.error_to_string err));
  let private_added = read () in
  Alcotest.(check bool) "new private fact stays private"
    true (List.map (fun (f : World.world_fact) -> f.fact_id) private_added.facts = [first.fact_id]);
  Alcotest.(check int) "private write does not advance visible cursor" first.updated_seq
    (require_world private_added.last_committed_seq);
  let set_kind kind =
    change_history_fixture ~base_path (Printf.sprintf
      "UPDATE world_change_log SET kind = '%s' WHERE seq = %d" kind first.updated_seq)
  in
  let kind = World.change_event_kind_to_string World.Fact_upserted in
  set_kind "invalid";
  let incomplete = read () in
  Alcotest.(check bool) "a broken change row does not return the cached sequence" true
    (Result.is_error incomplete.last_committed_seq);
  Alcotest.(check int) "facts still readable" 1 (List.length incomplete.facts);
  let partial = whole () in
  Alcotest.(check bool) "partial answer was not cached" false (partial == whole ());
  set_kind kind;
  Alcotest.(check int) "repaired change log read" first.updated_seq
    (require_world (read ()).last_committed_seq);
  (* Losing the evidence for the two writes leaves one visible gap. A new
     snapshot and a new history read must still describe the same revision. *)
  change_history_fixture ~base_path "DELETE FROM world_change_evidence";
  let diff = world_changes ~base_path (Range_window Window_24h) in
  Alcotest.(check int) "only the shared gap counts" 1 diff.missing_evidence;
  Alcotest.(check int) "a gap has no claim to quote" 0 (List.length diff.changes);
  Alcotest.(check int) "private gap does not move the reader" first.updated_seq diff.observed_rev;
  Alcotest.(check int) "the view stays in step with its history" diff.observed_rev
    (require_world (read ()).last_committed_seq)

let edge_sentence = "The pier crew gave this reason."
let retired_sentence = "The pier crew took this one back."

(* In the World each Keeper proposed one fact and both proposed a third. The two
   Keepers' own facts contradict each other, and another fact of "other" was
   taken back. *)
let publish_two_keepers ~base_path =
  let mine = publish ~base_path 101. writer_sentence in
  let theirs = publish ~base_path ~proposers:["other"] 102. other_sentence in
  let (_ : World.world_fact) =
    publish ~base_path ~proposers:["other"; "writer"] 103. joint_sentence in
  let (_ : World.world_edge) =
    Masc.World_memory_facts.add_edge ~base_path ~now:104. ~actor:"writer" ~from_fact_id:mine.fact_id
      ~to_fact_id:theirs.fact_id ~kind:Contradicts ~reason:edge_sentence |> require_world in
  let dropped = publish ~base_path ~proposers:["other"] 105. "The pier was moved." in
  let (_ : World.world_fact) =
    Masc.World_memory_facts.transition ~base_path ~now:106. ~actor:"other"
      ~fact_id:dropped.fact_id ~to_lifecycle:Molted ~reason:retired_sentence |> require_world in
  let (_ : World.world_digest * bool) =
    Masc.World_memory_digest.commit ~base_path ~now:107. ~actor:"writer" () |> require_world in
  mine

let test_a_world_view_is_cut_for_its_reader () = with_base @@ fun base_path ->
  let module V = Masc.World_memory_view in
  let mine = publish_two_keepers ~base_path in
  let view reads_keeper =
    match V.read ~reads_keeper ~base_path |> require_world with
    | V.Available view -> view
    | V.Missing -> Alcotest.fail "the World database is not read" in
  let reads_writer = String.equal "writer" in
  (* One cached read serves both readers, whoever comes first. *)
  let first = view reads_writer in
  let whole = view reads_all in
  let cut = view reads_writer in
  (* Every string of the view, wherever it stands. *)
  let holds (view : V.available) = String_util.contains_substring (Marshal.to_string view []) in
  List.iter (fun sentence ->
    Alcotest.(check (list bool)) (sentence ^ " is told to a reader of both Keepers alone")
      [true; false; false] [holds whole sentence; holds first sentence; holds cut sentence])
    [ other_sentence; joint_sentence; edge_sentence ];
  Alcotest.(check (list string)) "a reader keeps the fact of its own Keeper" [mine.fact_id]
    (List.map (fun (fact : World.world_fact) -> fact.fact_id) cut.facts);
  let digested (view : V.available) =
    Option.map (fun (digest : World.world_digest) -> digest.fact_count) view.digest in
  Alcotest.(check (pair (option int) (option int))) "each digest is over the facts of its view"
    (Some (List.length whole.facts), Some (List.length cut.facts)) (digested whole, digested cut);
  let newest (view : V.available) = require_world view.last_committed_seq in
  Alcotest.(check int) "its own fact is the newest change it is told of" mine.updated_seq
    (newest cut);
  (* The other Keeper's fact then changes far more often. *)
  let theirs =
    List.find (fun (fact : World.world_fact) -> String.equal fact.claim other_sentence)
      whole.facts in
  change_history_fixture ~base_path
    (Printf.sprintf
       "WITH RECURSIVE later(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM later WHERE n < 1000) \
        INSERT INTO world_change_log(seq, kind, target_id, summary, actor, recorded_at) \
        SELECT 1000 + n, '%s', '%s', 'later', 'other', 108.0 FROM later"
       (World.change_event_kind_to_string World.Fact_upserted) theirs.fact_id);
  Alcotest.(check int) "another Keeper's changes do not push the reader's own out"
    mine.updated_seq (newest (view reads_writer))

(* Adding and retracting unreadable records (facts, edges, unreadable index
   entries, and store-wide digest commits) must leave every aggregate, count,
   summary, and cursor identical for an unauthorized reader. *)
let test_unreadable_records_leave_aggregates_and_cursors_unchanged () =
  with_base @@ fun base_path ->
  let module V = Masc.World_memory_view in
  let reads_writer = String.equal "writer" in
  let view reads_keeper =
    match V.read ~reads_keeper ~base_path |> require_world with
    | V.Available v -> v
    | V.Missing -> Alcotest.fail "expected World database"
  in
  let mine = publish ~base_path 101. writer_sentence in
  ignore
    (Masc.World_memory_index.put ~base_path ~now:102. ~actor:"writer"
       { entry_id = "wiki:harbour"
       ; kind = World.Wiki_page
       ; title = "Harbour Guide"
       ; uri = "masc://wiki/harbour"
       ; summary = "Public harbour guide"
       ; facets = [ "wiki" ]
       ; sha256 = None
       }
     |> require_world);
  ignore (Masc.World_memory_digest.commit ~base_path ~now:103. ~actor:"writer" () |> require_world);
  let indexed (view : V.available) =
    Option.fold view.digest ~none:0 ~some:(fun (digest : World.world_digest) ->
      digest.wiki_count + digest.resource_count)
  in
  let before = view reads_writer in
  let before_whole = view reads_all in
  let changes reads_keeper since_seq =
    Masc.World_memory_changes.read_log ~reads_keeper
      ~base_path ~since_seq ~limit:10
    |> require_world
  in
  let baseline, cursor = changes reads_writer 0 in
  Alcotest.(check bool) "public wiki entry is on the first page" true
    (List.exists (fun (e : World.change_event) -> e.target_id = "wiki:harbour") baseline);
  Alcotest.(check int) "the digest counts the entry it may read" 1 (indexed before);
  Alcotest.(check int) "the view and the change log name the same newest change" cursor
    (require_world before.last_committed_seq);
  (* The World diff answers for the same reader. A range past the changes it gets
     has no total, however far the log goes. *)
  let remembers keeper_id claim =
    let module Current = Masc.Keeper_memory_os_current in
    let module Memory = Masc.Keeper_memory_os_types in
    let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    let facts =
      [ Memory.observed ~claim ~category:Memory.Fact ~now:100.
          ~origin:{ Memory.kind = Memory.Authored; trace_id = "trace" } ]
    in
    let snapshot : Current.t =
      { revision = 1; updated_at = 100.
      ; source = { Current.kind = Current.Librarian; trace_id = "trace" }; facts
      ; change = { added = facts; removed = []; retained = 0; invalidated = [] } }
    in
    Fs_compat.mkdir_p keepers_dir;
    Fs_compat.save_file_atomic (Current.path_for_keepers_dir ~keepers_dir ~keeper_id)
      (Yojson.Safe.to_string (Current.to_json snapshot))
    |> require
  in
  remembers "writer" writer_sentence;
  let diffs reads_keeper =
    let ranges : Diff.diff_range list =
      [ Range_window Window_24h
      ; Range_revs { from_rev = 1; to_rev = None }
      ; world_range 1 (cursor + 1)
      ]
    in
    List.map (fun range -> all_of (world_changes ~base_path ~reads_keeper range)) ranges
  in
  let diffs_before = diffs reads_writer in
  let diffs_before_whole = diffs reads_all in
  let same_diffs when_ =
    Alcotest.(check bool) ("the World diff stays the same " ^ when_) true
      (diffs_before = diffs reads_writer)
  in
  (* Mutate ONLY unreadable records: add hidden Keeper's fact, edge, hidden index
     entries, and commit a new store-wide digest. *)
  let hidden = publish ~base_path ~proposers:[ "other" ] 104. other_sentence in
  ignore
    (Masc.World_memory_facts.add_edge ~base_path ~now:105. ~actor:"other"
       ~from_fact_id:hidden.fact_id ~to_fact_id:mine.fact_id
       ~kind:World.Contradicts ~reason:edge_sentence
     |> require_world);
  ignore
    (Masc.World_memory_index.put ~base_path ~now:106. ~actor:"other"
       { entry_id = "resource:other-memory"
       ; kind = World.Mcp_resource
       ; title = "Other Keeper Memory"
       ; uri = "masc://keepers/other/memory"
       ; summary = "Private Keeper resource"
       ; facets = [ "keeper:other" ]
       ; sha256 = None
       }
     |> require_world);
  ignore
    (Masc.World_memory_index.put ~base_path ~now:107. ~actor:"other"
       { entry_id = "resource:hidden-fact"
       ; kind = World.Mcp_resource
       ; title = "Hidden Fact"
       ; uri = ("masc://world-memory/facts/" ^ hidden.fact_id)
       ; summary = "Hidden fact link"
       ; facets = []
       ; sha256 = None
       }
     |> require_world);
  ignore (Masc.World_memory_digest.commit ~base_path ~now:108. ~actor:"other" () |> require_world);
  remembers "other" other_sentence;
  same_diffs "after adding unreadable records";
  Alcotest.(check bool) "a reader of both Keepers gets another World diff" false
    (diffs_before_whole = diffs reads_all);
  let after_add = view reads_writer in
  let after_add_whole = view reads_all in
  let next, same_cursor = changes reads_writer cursor in
  Alcotest.(check int) "no new visible row" 0 (List.length next);
  Alcotest.(check int) "hidden index updates do not move the page cursor" cursor same_cursor;
  let visible, advanced = changes reads_all cursor in
  Alcotest.(check bool) "a reader of the other Keeper receives its index event" true
    (advanced > cursor
     && List.exists (fun (e : World.change_event) -> e.target_id = "resource:other-memory") visible);
  Alcotest.(check bool) "the digest of a reader of both Keepers counts more entries" true
    (indexed after_add_whole > indexed before_whole);
  Alcotest.(check bool) "unauthorized view is identical after adding unreadable records" true
    (before = after_add);
  (* Retract the hidden fact and commit another store-wide digest. *)
  ignore
    (Masc.World_memory_facts.transition ~base_path ~now:109. ~actor:"other"
       ~fact_id:hidden.fact_id ~to_lifecycle:World.Molted ~reason:retired_sentence
     |> require_world);
  ignore (Masc.World_memory_digest.commit ~base_path ~now:110. ~actor:"other" () |> require_world);
  same_diffs "after retracting an unreadable record";
  let after_retract = view reads_writer in
  let next, same_cursor = changes reads_writer cursor in
  Alcotest.(check int) "hidden retirement adds no visible row" 0 (List.length next);
  Alcotest.(check int) "retirement leaves the page cursor unchanged" cursor same_cursor;
  Alcotest.(check bool) "unauthorized view is identical after retracting unreadable record" true
    (before = after_retract);
  (* Also verify Curator ledger inventory/summary invariance when an unreadable
     Keeper's claim is added and removed. *)
  let writer_only = ledger [ writer_sentence ] in
  Ledger.save ~base_path writer_only |> require;
  let inv () = View.inventory ~now:200. ~reads_keeper:reads_writer ~base_path () |> require in
  let sum () = View.summary ~reads_keeper:reads_writer ~base_path |> require in
  let inv_before = Yojson.Safe.to_string (inv ()) in
  let sum_before = Yojson.Safe.to_string (sum ()) in
  let with_other =
    let other_row : Ledger.pending_fact =
      { Ledger.fact = Ledger.Ordinary { keeper_id = "other"; claim_sha256 = Agent_core_sha256.hex other_sentence }
      ; claim = other_sentence
      }
    in
    match
      Ledger.apply writer_only ~selected:[ other_row ]
        [ { Ledger.fact = other_row.fact; decision = Ledger.Create_claim other_sentence } ]
    with
    | Ok value -> value
    | Error err -> Alcotest.fail (Ledger.apply_error_to_string err)
  in
  Ledger.save ~base_path with_other |> require;
  Alcotest.(check string) "Curator inventory unchanged when unreadable claim added"
    inv_before (Yojson.Safe.to_string (inv ()));
  Alcotest.(check string) "Curator summary unchanged when unreadable claim added"
    sum_before (Yojson.Safe.to_string (sum ()));
  Ledger.save ~base_path writer_only |> require;
  Alcotest.(check string) "Curator inventory unchanged when unreadable claim retracted"
    inv_before (Yojson.Safe.to_string (inv ()));
  Alcotest.(check string) "Curator summary unchanged when unreadable claim retracted"
    sum_before (Yojson.Safe.to_string (sum ()))

let test_a_world_diff_is_cut_for_its_reader () = with_base @@ fun base_path ->
  let (_ : World.world_fact) = publish_two_keepers ~base_path in
  let read reads_keeper = world_changes ~base_path ~reads_keeper (Range_window Window_24h) in
  let whole = read reads_all and cut = read (String.equal "writer") in
  let tells diff = String_util.contains_substring (Marshal.to_string (all_of diff) []) in
  List.iter (fun sentence ->
    Alcotest.(check (pair bool bool)) (sentence ^ " is told to a reader of both Keepers alone")
      (true, false) (tells whole sentence, tells cut sentence))
    [ other_sentence; joint_sentence; retired_sentence ];
  let counts (diff : Diff.world_diff) =
    [ claims_changed Added diff; claims_changed Retracted diff; diff.total_claims_now ] in
  Alcotest.(check (list int)) "every change of both Keepers" [4; 1; 3] (counts whole);
  Alcotest.(check (list int)) "the changes of the Keeper it may read" [1; 0; 1] (counts cut);
  check_endpoint "the total of a reader of both Keepers" (Some 3) whole;
  check_endpoint "a change it may not read leaves the total known" (Some 1) cut

let test_world_balance () = with_base @@ fun base_path ->
  let first = publish ~base_path 101. "alpha" in
  let _ = publish ~base_path ~scope:"keeper:writer" 102. "personal" in
  let second = publish ~base_path 102. "beta" in
  let _ = world_write ~base_path ~scope:"workspace" ~fact_id:first.fact_id
      ~now:103. ~actor:"writer" "edited" in
  let retired =
    Masc.World_memory_facts.transition ~base_path ~now:104. ~actor:"writer"
      ~fact_id:first.fact_id ~to_lifecycle:Molted ~reason:"old" |> require_world in
  let r a b = world_changes ~base_path (world_range a b) in
  let past = r first.created_seq second.created_seq in
  Alcotest.(check int) "current public inventory" 1 past.total_claims_now;
  Alcotest.(check int) "the personal write is not a public event" 2
    (List.length past.changes);
  check_endpoint "later edit and withdrawal" (Some 2) past;
  check_endpoint "same snapshot at the end" (Some 1) (r 1 retired.updated_seq);
  check_endpoint "past time window" (Some 2)
    (world_changes ~base_path ~now:103.5 (Range_window Window_24h));
  check_endpoint "requested revision has not occurred" None (r 1 (retired.updated_seq + 1));
  change_history_fixture ~base_path
    (Printf.sprintf "DELETE FROM world_change_evidence WHERE seq = %d" retired.updated_seq);
  check_endpoint "missing evidence after the window" None (r 1 second.created_seq)

let test_world_balance_visibility () = with_base @@ fun base_path ->
  let first = publish ~base_path 101. "alpha" in
  let old = publish ~base_path 102. "formerly public" in
  let _ = world_write ~base_path ~scope:"keeper:writer" ~fact_id:old.fact_id
      ~now:103. ~actor:"writer" "private" in
  let visible = publish ~base_path 104. "another public fact" in
  let r a b = world_changes ~base_path (world_range a b) in
  check_endpoint "a hidden transition is not zero public flow" None
    (r first.created_seq first.created_seq);
  check_endpoint "the old transition predates this range" (Some 2)
    (r visible.created_seq visible.created_seq)

(* The row of an edge names the fact the edge starts at. A row that names
   another fact does not say what changed. *)
let test_an_edge_row_names_where_it_starts () = with_base @@ fun base_path ->
  let other = publish ~base_path 101. "alpha" in
  let first = publish ~base_path 102. "beta" in
  let second = publish ~base_path 103. "gamma" in
  let edge =
    Masc.World_memory_facts.add_edge ~base_path ~now:104. ~actor:"writer"
      ~from_fact_id:first.fact_id ~to_fact_id:second.fact_id ~kind:Refines ~reason:"more exact"
    |> require_world in
  let told () =
    world_changes ~base_path (world_range edge.created_seq edge.created_seq) in
  (match (told ()).changes with
   | [ Diff.World_edge { relation = Some relation; _ } ] ->
     Alcotest.(check (pair string string)) "the dated relation" ("beta", "gamma")
       (relation.from_claim, relation.to_claim);
     Alcotest.(check bool) "a refinement is not a replacement" true
       (Masc.World_memory_changes.replacement relation = None)
   | _ -> Alcotest.fail "the public refinement lost an endpoint");
  let _ = world_write ~base_path ~scope:"workspace" ~fact_id:second.fact_id
      ~now:107. ~actor:"writer" "edited target" in
  (match (told ()).changes with
   | [ Diff.World_edge { relation = Some relation; _ } ] ->
     Alcotest.(check string) "the target has not been rewritten" "gamma" relation.to_claim
   | _ -> Alcotest.fail "the relation disappeared after an edit");
  change_history_fixture ~base_path
    (Printf.sprintf "UPDATE world_change_log SET target_id = '%s' WHERE seq = %d" other.fact_id
       edge.created_seq);
  let diff = told () in
  Alcotest.(check bool) "a row of another fact lacks its evidence" true
    (diff.changes = [] && diff.missing_evidence = 1)

let test_replacement_keeps_the_versions_at_the_edge () = with_base @@ fun base_path ->
  let old = publish ~base_path 100. "before" in
  let successor = publish ~base_path ~proposers:["other"] 101. "first draft" in
  let revise ?(scope = "workspace") now text =
    world_write ~base_path ~scope ~proposers:["other"] ~fact_id:successor.fact_id
      ~now ~actor:"other" text in
  let then_ = revise 102. "as adopted" in
  let _ = Masc.World_memory_facts.transition ~base_path ~now:103. ~actor:"writer"
      ~fact_id:old.fact_id ~to_lifecycle:Superseded ~reason:"replaced" |> require_world in
  let edge = Masc.World_memory_facts.add_edge ~base_path ~now:104. ~actor:"writer"
      ~from_fact_id:successor.fact_id ~to_fact_id:old.fact_id ~kind:Supersedes
      ~reason:"correction" |> require_world in
  let range = world_range edge.created_seq edge.created_seq in
  let read ?reads_keeper range =
    let diff = world_changes ~base_path ?reads_keeper range in
    List.filter_map (function
      | Diff.World_edge row -> Option.bind row.relation Masc.World_memory_changes.replacement
      | World_claim _ | World_index _ -> None) diff.changes in
  let check_replacement range =
    match read range with
    | [ replacement ] ->
      Alcotest.(check (triple string string string)) "the replacement as recorded"
        (old.fact_id, old.claim, then_.claim)
        (replacement.predecessor_fact_id, replacement.predecessor_claim, replacement.successor_claim)
    | _ -> Alcotest.fail "expected one dated replacement" in
  check_replacement range;
  (* The clock moved backwards. Neither later write was the one adopted. *)
  let _ = revise 99. "later wording" in
  let _ = revise 98. "today" in
  check_replacement range;
  check_replacement (Range_window Window_24h);
  Alcotest.(check bool) "reader without the proposer sees no edge" true
    ((world_changes ~base_path ~reads_keeper:(String.equal "writer") range).changes = []);
  change_history_fixture ~base_path
    (Printf.sprintf "DELETE FROM world_fact_history WHERE seq = %d" then_.updated_seq);
  Alcotest.(check bool) "an archive gap never borrows the next edit" true (read range = []);
  let _ = revise ~scope:"keeper:other" 111. "private now" in
  Alcotest.(check bool) "privacy now also withdraws the historical edge" true
    ((world_changes ~base_path range).changes = [])

let test_replacement_chain_keeps_each_hop () = with_base @@ fun base_path ->
  let replace now (older : World.world_fact) (newer : World.world_fact) =
    let _ = Masc.World_memory_facts.transition ~base_path ~now ~actor:"writer"
        ~fact_id:older.fact_id ~to_lifecycle:Superseded ~reason:"replaced" |> require_world in
    Masc.World_memory_facts.add_edge ~base_path ~now ~actor:"writer"
      ~from_fact_id:newer.fact_id ~to_fact_id:older.fact_id ~kind:Supersedes
      ~reason:"correction" |> require_world in
  let a = publish ~base_path 10. "first" in
  let b = publish ~base_path 11. "initial successor" in
  let first = replace 12. a b in
  let b' = world_write ~base_path ~fact_id:b.fact_id ~scope:"workspace" ~now:13.
      ~actor:"writer" "updated successor" in
  let c = publish ~base_path 14. "last" in
  let second = replace 15. b' c in
  let diff = world_changes ~base_path (world_range first.created_seq second.created_seq) in
  let pairs = List.filter_map (function
      | Diff.World_edge row ->
        Option.bind row.relation Masc.World_memory_changes.replacement
        |> Option.map (fun (r : Masc.World_memory_changes.public_replacement) ->
          r.predecessor_claim, r.successor_claim)
      | World_claim _ | World_index _ -> None) diff.changes in
  Alcotest.(check (list (pair string string))) "the middle memory has its own version at each end"
    [ a.claim, b.claim; b'.claim, c.claim ] pairs

let test_a_promotion_leaves_another_claim_alone () = with_base @@ fun base_path ->
  let scope = "workspace" and claim = "what the Keeper promotes" in
  let fact_id = World.fact_id_of_claim ~scope:(World.scope_of_string scope |> require) ~claim in
  let stored = world_write ~base_path ~fact_id ~scope ~now:101. ~actor:"writer" "another claim" in
  let promotion : Masc.Librarian_lifecycle.world_promotion =
    { source_fact_ids = []; claim; category = Fact; facets = []; scope; replaces = []; receipt = None } in
  (match
     Masc.World_memory_promotion.apply ~base_path ~now:102. ~keeper_id:"writer"
       ~shared_claim:(fun ~keeper_id:_ ~source_fact_ids:_ -> None) [ promotion ]
   with
   | Error (Masc.World_memory_db.Invalid_state _) -> ()
   | Error (Masc.World_memory_db.Db_unavailable detail) -> Alcotest.fail detail
   | Ok _ -> Alcotest.fail "a promotion wrote over a fact of another claim");
  let { Masc.World_memory_snapshot.facts; _ } =
    Masc.World_memory_snapshot.read ~base_path () |> require_world in
  Alcotest.(check bool) "the stored fact keeps its text and revision" true (facts = [ stored ])

let test_world_balance_gaps () = with_base @@ fun base_path ->
  let a = publish ~base_path 101. "alpha" in
  let b = publish ~base_path 102. "beta" in
  let c = publish ~base_path 103. "gamma" in
  let r a b = world_changes ~base_path (world_range a b) in
  change_history_fixture ~base_path
    (Printf.sprintf "DELETE FROM world_change_log WHERE seq = %d" b.created_seq);
  check_endpoint "gap after selected row" None (r a.created_seq a.created_seq);
  check_endpoint "gap inside selected rows" None (r a.created_seq c.created_seq);
  change_history_fixture ~base_path
    (Printf.sprintf "DELETE FROM world_change_log WHERE seq = %d" a.created_seq);
  check_endpoint "pruned prefix may hide a date" None
    (world_changes ~base_path (Range_window Window_24h));
  check_endpoint "fully retained revision suffix" (Some 3) (r c.created_seq c.created_seq);
  change_history_fixture ~base_path
    (Printf.sprintf "UPDATE world_change_log SET recorded_at = 1e18 WHERE seq = %d" c.created_seq);
  let undated = r c.created_seq c.created_seq in
  check_endpoint "unplaced event" None undated;
  Alcotest.(check (list (option (float 0.)))) "a time that is no date is no time" [ None ]
    (change_dates undated)

let test_world_balance_anchor () = with_base @@ fun base_path ->
  let first = publish ~base_path 101. "alpha" in
  let second = publish ~base_path 102. "beta" in
  let r () = world_changes ~base_path (world_range first.created_seq first.created_seq) in
  check_endpoint "intact stock" (Some 1) (r ());
  change_history_fixture ~base_path
    (Printf.sprintf "UPDATE world_facts SET claim='other' WHERE updated_seq=%d" second.updated_seq);
  check_endpoint "fact version disagrees with the last recorded write" None (r ())

let test_world_prior_visibility () = with_base @@ fun base_path ->
  let a = publish ~base_path 101. "initially public" in
  let b = publish ~base_path 102. "public" in
  let hidden = world_write ~base_path ~fact_id:a.fact_id ~scope:"keeper:writer" ~now:103.
      ~actor:"writer" "personal" in
  let past () = world_changes ~base_path (world_range b.updated_seq b.updated_seq) in
  check_endpoint "unrepresented change" None (past ());
  change_history_fixture ~base_path
    (Printf.sprintf {|UPDATE world_change_evidence SET evidence=
        replace(evidence,'"scope":"workspace"','"scope":"keeper:writer"') WHERE seq=%d|}
       hidden.updated_seq);
  check_endpoint "event before the lower bound contradicts the previous scope" None (past ())

let test_world_prior_stock () = with_base @@ fun base_path ->
  let a = publish ~base_path 101. "earlier" in
  let b = publish ~base_path 102. "selected" in
  let past () = world_changes ~base_path (world_range b.updated_seq b.updated_seq) in
  check_endpoint "include stock carried from before the request" (Some 2) (past ());
  change_history_fixture ~base_path
    (Printf.sprintf "DELETE FROM world_facts WHERE updated_seq=%d" a.updated_seq);
  check_endpoint "the earlier public event still has to explain its fact" None (past ())

let test_world_lost_tail () = with_base @@ fun base_path ->
  let a = publish ~base_path 101. "first" in
  let _ = Masc.World_memory_index.put ~base_path ~now:102. ~actor:"operator"
            { entry_id = "notes"
            ; kind = Wiki_page
            ; title = "Notes"
            ; uri = "notes"
            ; summary = "page"
            ; facets = []
            ; sha256 = None
            } |> require_world in
  let past () = world_changes ~base_path (world_range a.updated_seq a.updated_seq) in
  check_endpoint "a recorded auxiliary event is neutral" (Some 1) (past ());
  change_history_fixture ~base_path
    "DELETE FROM world_change_log WHERE kind='index_upserted'";
  check_endpoint "the feed no longer reaches the allocated revision" None (past ())

let test_world_before_text () = with_base @@ fun base_path ->
  let a = publish ~base_path ~scope:"keeper:writer" 101. "personal" in
  let public = world_write ~base_path ~fact_id:a.fact_id ~scope:"workspace" ~now:102.
      ~actor:"writer" "shared" in
  let _ = publish ~base_path 103. "independent" in
  change_history_fixture ~base_path
    (Printf.sprintf {|UPDATE world_change_evidence SET evidence=
        replace(evidence,'"scope":"keeper:writer"','"scope":"workspace"') WHERE seq=%d|}
       public.updated_seq);
  let diff = world_changes ~base_path (world_range 1 (public.updated_seq + 1)) in
  check_endpoint "contradictory visibility" None diff;
  Alcotest.(check int) "do not publish a contradicted predecessor" 0
    (claims_changed Updated diff);
  Alcotest.(check int) "unrelated changes remain visible" 1 (claims_changed Added diff)

let test_world_archived_previous () = with_base @@ fun base_path ->
  let first = publish ~base_path 101. "first" in
  let second = world_write ~base_path ~fact_id:first.fact_id ~scope:"workspace" ~now:102.
      ~actor:"writer" "revision" in
  change_history_fixture ~base_path
    (Printf.sprintf "DELETE FROM world_change_log WHERE seq=%d" first.updated_seq);
  let revision () = world_changes ~base_path
      (world_range second.updated_seq second.updated_seq) in
  check_endpoint "the exact previous version survives in fact history" (Some 1) (revision ());
  change_history_fixture ~base_path
    (Printf.sprintf "UPDATE world_fact_history SET claim='altered' WHERE seq=%d" first.updated_seq);
  check_endpoint "archived previous version disagrees" None (revision ())

let test_world_timestamps () = with_base @@ fun base_path ->
  let _ = publish ~base_path 101. "first" in
  let b = publish ~base_path 103. "second" in
  let past () = world_changes ~base_path ~now:102.5 (Range_window Window_24h) in
  check_endpoint "exclude a later write" (Some 1) (past ());
  change_history_fixture ~base_path
    (Printf.sprintf "UPDATE world_change_log SET recorded_at=102 WHERE seq=%d" b.updated_seq);
  check_endpoint "fact history records a different timestamp" None (past ())

let test_world_unrepresentable_time () = with_base @@ fun base_path ->
  let a = publish ~base_path 101. "first" in
  let b = publish ~base_path 102. "second" in
  change_history_fixture ~base_path
    (Printf.sprintf "UPDATE world_change_log SET recorded_at=1e999 WHERE seq=%d" a.updated_seq);
  let diff = world_changes ~base_path (world_range a.updated_seq a.updated_seq) in
  check_endpoint "no date" None diff;
  Alcotest.(check int) "undated fact remains readable" 1 (claims_changed Added diff);
  Alcotest.(check (list (option (float 0.)))) "an endless time is no time" [ None ]
    (change_dates diff);
  let both = world_changes ~base_path (world_range a.updated_seq b.updated_seq) in
  Alcotest.(check (list (option (float 0.)))) "a revision range keeps both changes"
    [ None; Some 102. ] (change_dates both);
  let period = world_changes ~base_path ~now:103. (Range_window Window_24h) in
  Alcotest.(check (list (option (float 0.)))) "a time window selects only the dated change"
    [ Some 102. ] (change_dates period)

let source_read_cost () = with_base @@ fun base_path ->
  let module Reader = Masc.Server_world_memory in
  let module Groups = Masc.World_memory_sources in
  let ordinary = "Departure at noon" in
  let make claim source_fact_ids =
    let fact_id = World.fact_id_of_claim ~scope:(World.Shared "workspace") ~claim in
    let provenance = World.Proposed_by { keeper_id = "writer"; source_fact_ids; board_threads = [] } in
    let fact = Masc.World_memory_facts.put ~base_path ~fact_id ~scope:"workspace" ~now:1.
        ~actor:"writer" ~claim ~category:Fact ~facets:[] ~provenance ~lifecycle:Working
      |> require_world in
    [1, Reader.reference (`Assoc ["kind", `String "memory"; "fact_id", `String fact_id;
                               "revision", `Int fact.revision]) |> require]
  in
  let plain = make "No address" [] in
  let linked = make "Boarding time" [Masc.Keeper_memory_os_types.memory_id_of_claim ordinary] in
  let target = Reader.Pinned 1 in
  let check = function
    | Ok result -> result
    | Error _ -> Alcotest.fail "current read failed"
  in
  let first rows expected =
    let view = Reader.read ~base_path ~reads_keeper:reads_all ~target ~period:None rows |> check in
    match Reader.find view 1 with
    | Some { origin = Current_fact {alignment; _}; _ } when alignment = expected -> view
    | _ -> Alcotest.fail "wrong visible classification"
  in
  List.iter (fun size ->
    let entries = ordinary :: List.init (size - 1) (fun i -> Printf.sprintf "Different timetable %d" i) in
    Ledger.save ~base_path (ledger entries) |> require;
    let control = first plain Groups.Unresolved in
    let observed = first linked Groups.One_claim in
    let measure label rows view order =
      let bytes = Gc.allocated_bytes () and start = Unix.gettimeofday () and cpu = Sys.time () in
      let result = Reader.recheck ~base_path ~reads_keeper:reads_all ~target rows view (Reader.Used [1]) in
      let used = Sys.time () -. cpu and time = Unix.gettimeofday () -. start in
      let allocated = Gc.allocated_bytes () -. bytes in
      check result;
      Printf.eprintf "WORLD_READ,%d,%s,%d,%.5f,%.5f,%.0f\n%!"
        size label order (time *. 1000.) (used *. 1000.) allocated
    in
    for i = 1 to 16 do
      let early, late = if i mod 2 = 0
        then measure "legacy" plain control, measure "ordinary" linked observed
        else measure "ordinary" linked observed, measure "legacy" plain control in
      early i; late i
    done;
    Ledger.save ~base_path (ledger ~conflict:"Change" entries) |> require;
    (match Reader.recheck ~base_path ~reads_keeper:reads_all ~target linked observed (Reader.Used [1]) with
     | Error Reader.Changed -> ()
     | _ -> Alcotest.fail "a reclassification must withdraw the report"))
    [24; 4000]
;;

let () = Alcotest.run "workspace memory ledger view"
  [ "world window",
    [ Alcotest.test_case "measure source reads" `Quick source_read_cost
    ; Alcotest.test_case "same snapshot and old public total" `Quick test_world_balance
    ; Alcotest.test_case "visibility crossing" `Quick test_world_balance_visibility
    ; Alcotest.test_case "an edge row names where the edge starts" `Quick
        test_an_edge_row_names_where_it_starts
    ; Alcotest.test_case "a replacement keeps its dated sentences under edits and revocation" `Quick
        test_replacement_keeps_the_versions_at_the_edge
    ; Alcotest.test_case "an edited successor is later superseded" `Quick
        test_replacement_chain_keeps_each_hop
    ; Alcotest.test_case "a promotion leaves another claim alone" `Quick
        test_a_promotion_leaves_another_claim_alone
    ; Alcotest.test_case "gaps, retention and dates" `Quick test_world_balance_gaps
    ; Alcotest.test_case "current version" `Quick test_world_balance_anchor
    ; Alcotest.test_case "verify preceding visibility" `Quick test_world_prior_visibility
    ; Alcotest.test_case "verify earlier inventory" `Quick test_world_prior_stock
    ; Alcotest.test_case "check the allocated head" `Quick test_world_lost_tail
    ; Alcotest.test_case "contradicted predecessor is not shared" `Quick test_world_before_text
    ; Alcotest.test_case "previous version before retained log" `Quick test_world_archived_previous
    ; Alcotest.test_case "compare the independent timestamps" `Quick test_world_timestamps
    ; Alcotest.test_case "undated change" `Quick test_world_unrepresentable_time
    ; Alcotest.test_case "the World diff is cut for its reader" `Quick
        test_a_world_diff_is_cut_for_its_reader ]
  ; "summary consistency",
    [ Alcotest.test_case "atomic replacement never mixes versions" `Quick
        test_atomic_replacement_never_mixes_summary_versions;
      Alcotest.test_case "missing and corrupt remain distinct" `Quick
        test_summary_does_not_hide_missing_or_corrupt_ledger;
      Alcotest.test_case "inventory defers bodies and search selects context" `Quick
        test_deferred_inventory_and_selected_search;
      Alcotest.test_case "inventory representation matches schema" `Quick
        test_inventory_representation;
      Alcotest.test_case "a missing workspace is rejected across read views" `Quick
        test_missing_workspace_is_not_a_missing_ledger;
      Alcotest.test_case "a ledger read is cut for its reader" `Quick
        test_a_ledger_read_is_cut_for_its_reader;
      Alcotest.test_case "a World view is cut for its reader" `Quick
        test_a_world_view_is_cut_for_its_reader;
      Alcotest.test_case "unreadable add/retract leaves World and Curator aggregates unchanged" `Quick
        test_unreadable_records_leave_aggregates_and_cursors_unchanged;
      Alcotest.test_case "short Korean and ASCII queries remain retrievable" `Quick
        test_short_queries_remain_retrievable;
      Alcotest.test_case "index failure preserves matches without filler" `Quick
        test_index_failure_preserves_matching_without_filler;
      Alcotest.test_case "200 IDs reuse one immutable resolution" `Quick
        test_resolved_snapshot_serves_many_ids_without_rereading;
      Alcotest.test_case "curator reads its own generation with an existing MVCC store" `Quick
        test_curator_ledger_reads_its_own_generation_in_an_mvcc_workspace;
      Alcotest.test_case "World history outlives the bounded log" `Quick
        test_world_history_outlives_the_log;
      Alcotest.test_case "World history observes event-time and current visibility" `Quick
        test_world_exact_history_uses_public_visibility_at_write_and_read;
      Alcotest.test_case "a private fact of a refused name fails no read" `Quick
        test_a_private_fact_of_a_refused_name_fails_no_read;
      Alcotest.test_case "World fact and history roll back together" `Quick
        test_world_update_and_history_share_one_transaction;
      Alcotest.test_case "bounded World history retains endpoints and typed writers" `Quick
        test_world_history_ends_and_writer_are_retained;
      Alcotest.test_case "an unreadable World database is told from an absent one" `Quick
        test_world_database_presence_tells_unreadable_from_absent;
      Alcotest.test_case "Keeper and World Memory expose the same active conflicts" `Quick
        test_keeper_sees_only_shared_active_conflicts;
      Alcotest.test_case "a Keeper distinguishes an absent store from an unreadable one" `Quick
        test_keeper_distinguishes_no_store_from_unreadable;
      Alcotest.test_case "world cache tracks commits and retries partial history" `Quick
        test_world_view_rechecks_other_connections;
      Alcotest.test_case "the World diff answers by database state" `Quick
        test_world_diff_answers_by_database_state;
      Alcotest.test_case "failed fact updates cannot replace the Curator" `Quick
        test_missing_world_facts_cannot_displace_the_curator;
      Alcotest.test_case "rejected inputs never create the World store" `Quick
        test_invalid_first_write_keeps_the_curator ] ]
