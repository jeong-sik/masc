open Alcotest

module World = Masc.World_memory_types
module Ledger = Masc.Workspace_memory_ledger
module Reader = Masc.Keeper_workspace_memory_read
module Json = Yojson.Safe.Util

let with_workspace f =
  let base_path = Filename.temp_dir "keeper-shared-memory" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () -> f base_path)
;;

let require = function Ok value -> value | Error detail -> fail detail
let world result = Result.map_error Masc.World_memory_db.error_to_string result |> require
let keeper_name = "reader"

let publish base_path ?(scope = "workspace") ?(lifecycle = World.Working) ?sources owner now claim =
  let fact_id = World.fact_id_of_claim ~scope:(World.scope_of_string scope |> require) ~claim in
  let source_fact_ids = Option.value sources ~default:[owner ^ "-source"] in
  let provenance = World.Proposed_by { keeper_id = owner; source_fact_ids; board_threads = [] } in
  let fact =
    Masc.World_memory_facts.put ~base_path ~now ~actor:owner ~fact_id ~scope ~claim
      ~category:Fact ~facets:[] ~provenance ~lifecycle |> world
  in
  fact.fact_id
;;

let link base_path now from_fact_id kind to_fact_id =
  Masc.World_memory_facts.add_edge ~base_path ~now ~actor:keeper_name ~from_fact_id ~to_fact_id
    ~kind ~reason:"compare the schedules" |> world |> ignore
;;

let retire base_path now fact_id to_lifecycle =
  Masc.World_memory_facts.transition ~base_path ~now ~actor:keeper_name ~fact_id
    ~to_lifecycle ~reason:"old schedule" |> world |> ignore
;;

let inventory = `Assoc []
let index = `Assoc ["view", `String "index"]
let conflicts = `Assoc ["view", `String "conflicts"]
let detail id = `Assoc ["id", `String id]

let read base_path args =
  let result = Reader.handle ~keeper_name ~base_path ~args in
  match result.disposition, result.data with
  | Tool_result.Completed (), Some json -> Json.member "workspace_memory" json
  | Tool_result.Completed (), None -> fail "missing workspace memory result"
  | (Tool_result.Deferred () | Tool_result.Failed _), _ -> fail result.raw_output
;;

let items key json = Json.member key json |> Json.to_list
let field key json = Json.member key json |> Json.to_string
let endpoints row = field "from_fact_id" row, field "to_fact_id" row
let pairs = list (pair string string)

let check_conflicts base_path expected =
  let counts = read base_path inventory in
  check int "inventory count" (List.length expected) Json.(counts |> member "conflict_count" |> to_int);
  check bool "inventory omits conflict details" false (List.mem_assoc "conflicts" (Json.to_assoc counts));
  let focused = read base_path conflicts in
  check bool "the conflict read omits claim and resource bodies" true
    (Json.member "claims" focused = `Null && Json.member "index" focused = `Null);
  check pairs "the focused read names exactly the readable endpoints" expected
    (List.map endpoints (items "conflicts" focused));
  let rows = read base_path index |> items "conflicts" in
  check pairs "the index names both shared, active endpoints" expected (List.map endpoints rows)
;;

let conflicting_ids base_path query fact_id =
  let page = read base_path (`Assoc ["query", `String query]) in
  match items "matches" page with
  | [hit] ->
    check string "the search still returns only the requested fact" fact_id (field "target_id" hit);
    check int "a reference does not inflate the number of matches" 1 Json.(member "total_matches" page |> to_int);
    List.map Json.to_string (items "conflicting_fact_ids" hit)
  | _ -> fail "expected one matching fact"
;;

let test_open_both_sides () =
  with_workspace @@ fun base_path ->
  let mine = publish base_path keeper_name 1. "Shop opens at nine" in
  let other = publish base_path ~lifecycle:World.Canonical "writer" 2. "Shop opens at noon" in
  let hidden = publish base_path ~scope:"keeper:reader" keeper_name 3. "Personal note" in
  link base_path 4. hidden World.Contradicts mine;
  link base_path 5. other World.Contradicts hidden;
  (match Masc.World_memory_facts.add_edge ~base_path ~now:5.5 ~actor:keeper_name
           ~from_fact_id:mine ~to_fact_id:mine ~kind:World.Contradicts ~reason:"same record" with
   | Error (Masc.World_memory_db.Invalid_state _) -> ()
   | Ok _ | Error (Db_unavailable _) -> fail "a fact cannot be its own opposing witness");
  check_conflicts base_path [];
  check (list string) "even the reader's own private conflict stays private" []
    (conflicting_ids base_path "nine" mine);
  link base_path 6. mine World.Contradicts other;
  check (list string) "the outgoing peer has none of the queried words" [other]
    (conflicting_ids base_path "nine" mine);
  check (list string) "a canonical fact still names the incoming challenge" [mine]
    (conflicting_ids base_path "noon" other);
  let counts = read base_path inventory in
  check int "shared facts" 2 Json.(counts |> member "fact_count" |> to_int);
  check int "canonical facts" 1 Json.(counts |> member "canonical_count" |> to_int);
  check int "one public contradiction" 1 Json.(counts |> member "conflict_count" |> to_int);
  let listing = read base_path index in
  let sources fact =
    Json.member "provenance" fact |> items "source_fact_ids" |> List.map Json.to_string
  in
  let mine_sources = ["reader-source"] in
  let claims = items "claims" listing |> List.map (fun fact -> field "fact_id" fact, sources fact) in
  check (list (pair string (list string))) "only the reader's own sources survive"
    (List.sort compare [mine, mine_sources; other, []]) (List.sort compare claims);
  let from_id, to_id =
    match items "conflicts" listing with
    | [row] ->
      check bool "a World conflict has no separate ID" false (List.mem_assoc "id" (Json.to_assoc row));
      endpoints row
    | _ -> fail "expected just the public pair"
  in
  let open_fact id expected_id expected_sources =
    let result = read base_path (detail id) in
    check bool "listed endpoint opens" true Json.(result |> member "found" |> to_bool);
    let fact = Json.member "fact" result in
    check string "the selected fact" expected_id (field "fact_id" fact);
    check (list string) "same source visibility as the index" expected_sources (sources fact);
    check pairs "both directions withhold the private peer" [mine, other]
      (items "edges" result |> List.map endpoints)
  in
  open_fact from_id mine mine_sources;
  open_fact to_id other [];
  check bool "even the reader's private fact stays outside shared memory" false
    Json.(read base_path (detail hidden) |> member "found" |> to_bool);
  link base_path 7. other World.Contradicts mine;
  check (list string) "reciprocal links name a fact once" [other]
    (conflicting_ids base_path "nine" mine)
;;

let test_recover_a_world_id () =
  with_workspace @@ fun base_path ->
  let original = publish base_path keeper_name 1. "The ferry leaves at noon" in
  let missing = World.fact_id_of_claim ~scope:(World.Shared "workspace") ~claim:"An unwritten fact" in
  let check_incomplete id =
    let short = String.sub id 0 15 in
    let answer = Reader.handle ~keeper_name ~base_path ~args:(detail short) in
    check bool "an incomplete ID is refused before lookup, even for a unique prefix" true
      (answer.disposition = Tool_result.Failed Tool_result.Policy_rejection
       && answer.failure_effect_disposition = Tool_result.Proven_pre_effect)
  in
  check_incomplete original;
  check_incomplete missing;
  check bool "a complete absent ID still gives a negative lookup" false
    Json.(read base_path (detail missing) |> member "found" |> to_bool);
  let page = read base_path (`Assoc [ "query", `String "ferry" ]) in
  let hit = match items "matches" page with [hit] -> hit | _ -> fail "expected one ferry fact" in
  let opened = read base_path (detail (field "target_id" hit)) in
  check string "the ID from the search opens the same fact" original
    (field "fact_id" (Json.member "fact" opened))
;;

let test_recorded_search_words () =
  with_workspace @@ fun base_path ->
  let phrase = "야간\u{3000}부두" in
  let id = publish base_path keeper_name 1. (phrase ^ " 예약") in
  let query = phrase ^ " 휴무" in
  let input = `Assoc [ "query", `String query ] in
  let execution = Reader.handle ~keeper_name ~base_path ~args:input in
  let payload = match execution.data with Some page -> page | None -> fail execution.raw_output in
  let page = Json.member "workspace_memory" payload in
  check string "the original spelling identifies the request" query (field "query" page);
  check string "the reader records the expression it searched" "야간 부두 휴무" (field "searched_as" page);
  let hit = match items "matches" page with [row] -> row | _ -> fail "expected one partial fact" in
  check string "the fact retains its original identity" id (field "target_id" hit);
  let replace name value obj = `Assoc ((name, value) :: List.remove_assoc name (Json.to_assoc obj)) in
  let captured result = Reader.captured ~input ~payload:(replace "workspace_memory" result payload) in
  let words result = match captured result with
    | Some (Reader.Search_page { facts = [{matched_terms = Matched terms; _}]; _ }) -> terms
    | _ -> fail "the verified search page lost its partial evidence"
  in
  check (list string) "the two words of the supplied phrase matched" ["야간"; "부두"] (words page);
  check bool "a different lookup cannot vouch for this hit" true
    (Option.is_none (captured (replace "searched_as" (`String "야간 부두 예약") page)));
  let literal = `Assoc (List.remove_assoc "searched_as" (Json.to_assoc page)) in
  check bool "an unsplit expression cannot attest two separate words" true
    (Option.is_none (captured literal));
  let unsplit = replace "matched_terms" (`List [`String phrase]) hit in
  check (list string) "a recorded literal match keeps the wide separator" [phrase]
    (words (replace "matches" (`List [unsplit]) literal));
  let many = String.concat "\u{202f}" ("부두" :: List.init Masc.World_memory_search.max_words string_of_int) in
  let shortened = read base_path (`Assoc ["query", `String many]) in
  check bool "narrow spaces cannot hide a word beyond the World query limit" true
    (Json.(shortened |> member "query_truncated" |> to_bool)
     && Json.member "all_terms_count" shortened = `Null
     && Json.member "searched_as" shortened = `Null);
  let blank = Reader.handle ~keeper_name ~base_path ~args:(`Assoc ["query", `String "\u{00a0}\u{3000}"]) in
  match blank.disposition with
  | Tool_result.Failed _ -> ()
  | Completed () | Deferred () -> fail "blank input entered search"
;;

let test_term_coverage_and_privacy () =
  with_workspace @@ fun base_path ->
  let search query = read base_path (`Assoc [ "query", `String query ]) in
  let complete = publish base_path keeper_name 1. "배포일은 목요일로 정했다. 프리징은 수요일이다." in
  let private_match =
    publish base_path ~scope:"keeper:reader" keeper_name 2. "배포 프리징"
  in
  let incidental = [ "게임 배포"; "배포 요약"; "공연 배포"; "배포 회의"; "배포 대기" ] in
  List.iteri (fun i text -> ignore (publish base_path "writer" (float_of_int (i + 3)) text))
    incidental;
  let result = search "배포 프리징" in
  let matches = items "matches" result in
  check string "both terms reach the first result" complete (field "target_id" (List.hd matches));
  check bool "a complete hit needs no repeated terms" true
    (List.assoc_opt "matched_terms" (Json.to_assoc (List.hd matches)) = None
     && items "all_terms_positions" result = [`Int 0]);
  List.iter (fun hit ->
    check (list string) "the incidental result matches only the deployment term"
      [ "배포" ] (List.map Json.to_string (items "matched_terms" hit))) (List.tl matches);
  check int "only one visible hit covers both terms" 1
    Json.(result |> member "all_terms_count" |> to_int);
  check bool "the remaining page does not count private evidence" true
    (Json.(result |> member "total_matches" |> to_int) = List.length incidental + 1
     && Json.(result |> member "truncated" |> to_bool)
     && List.for_all (fun hit -> field "target_id" hit <> private_match) matches);
  let partial = search "배포 missing" in
  check int "partial evidence is still available" 0 Json.(partial |> member "all_terms_count" |> to_int);
  check bool "partial hits remain readable" true (items "matches" partial <> []);
  let shortened = search ("배포 " ^ String.make 2048 'a') in
  check bool "the result cannot establish coverage of a shortened query" true
    (Json.(shortened |> member "query_truncated" |> to_bool)
     && Json.member "all_terms_count" shortened = `Null
     && not (List.mem_assoc "all_terms_positions" (Json.to_assoc shortened))
     && List.for_all (fun row -> not (List.mem_assoc "matched_terms" (Json.to_assoc row)))
          (items "matches" shortened));
  let cafe = publish base_path keeper_name 9. "Café by the water" in
  ignore (publish base_path keeper_name 10. "xCAFÉ");
  let action = publish base_path keeper_name 11. "The pilot deploys on Friday" in
  ignore (publish base_path keeper_name 12. "The team redeploys on Saturday");
  let stemmed = search "deployed" in
  check int "an English inflection cannot certify literal coverage" 0
    Json.(stemmed |> member "all_terms_count" |> to_int);
  (match items "matches" stemmed with
   | [hit] ->
     check string "the shared vocabulary finds an inflection without its trigram"
       action (field "target_id" hit);
     check int "no invented literal words" 0 (List.length (items "matched_terms" hit))
   | _ -> fail "expected one inflected term");
  let folded = search "CAFÉ" in
  check int "trigram case folding is broader than literal ASCII folding" 0
    Json.(folded |> member "all_terms_count" |> to_int);
  match items "matches" folded with
  | [hit] ->
    check string "the index-only hit remains accessible" cafe (field "target_id" hit);
    check (list string) "present, no literal matches" []
      (List.map Json.to_string (items "matched_terms" hit))
  | _ -> fail "expected one Unicode trigram hit"
;;

let test_spelling_before_stemming () =
  with_workspace @@ fun base_path ->
  let module Search = Masc.World_memory_search in
  let lookup reads_keeper =
    let page = world (Search.find ~reads_keeper ~base_path ~query:"operator"
        ~limit:Search.default_limit) in
    List.map (function
      | Search.Fact_hit (hit, _) -> hit.target_id, hit.score
      | Search.Resource_hit _ -> fail "unexpected resource") page.hits
  in
  let reader = String.equal keeper_name in
  let related = ["operation"; "operate"; "operating"; "operative"; "one operation"] in
  List.iteri (fun i word -> ignore (publish base_path keeper_name (Float.of_int (i + 1)) word)) related;
  ignore (publish base_path keeper_name 6. "cooperator");
  let fallback = lookup reader in
  check int "the related words can fill a page" Search.default_limit (List.length fallback);
  let exact = publish base_path "writer" 7.
      "The operator responsible for the long distance passenger line is named in the agreement." in
  check string "a short stem sibling cannot displace the requested word"
    exact (fst (List.hd (lookup (Fun.const true))));
  check (list (pair string (float 0.))) "an unreadable exact spelling cannot suppress or reorder the fallback"
    fallback (lookup reader);
  let page = read base_path (`Assoc ["query", `String "operator"]) in
  let shown = items "matches" page in
  check string "the literal record leads the Keeper's first page"
    exact (field "target_id" (List.hd shown));
  check bool "other records are retained as additional hits without literal evidence" true
    (Json.member "truncated" page = `Bool true &&
     List.for_all (fun row -> Json.member "matched_terms" row = `List []) (List.tl shown));
  check (list int) "its displayed position is backed by the literal word"
    [0] (List.map Json.to_int (items "all_terms_positions" page))
;;

let test_coverage_does_not_override_rank () =
  with_workspace @@ fun base_path ->
  let put i text = publish base_path keeper_name (float_of_int i) text in
  let notice = put 1 "안개로 결항" in
  let log = put 2 ("결항 사유 " ^ String.make 1800 'x') in
  List.iteri (fun i text -> ignore (put (i + 3) text))
    ["정비 사유"; "지각 사유"; "연기 사유"; "초대 사유"; "변경 사유"; "지연 사유"];
  let input = `Assoc ["query", `String "결항 사유"] in
  let result = Reader.handle ~keeper_name ~base_path ~args:input in
  let payload = match result.data with Some page -> page | None -> fail result.raw_output in
  let page = Json.member "workspace_memory" payload in
  let rows = items "matches" page in
  let ids = List.map (field "target_id") rows in
  check string "the concise notice reaches the caller before the long mention" notice (List.hd ids);
  let full = List.find_index (String.equal log) ids |> Option.get in
  check (list int) "the complete row has its own position" [full]
    (List.map Json.to_int (items "all_terms_positions" page));
  let first = world (Masc.World_memory_search.find ~base_path ~reads_keeper:(Fun.const true)
    ~query:"결항 사유" ~limit:1) in
  check bool "the first page excludes the complete hit but counts it" true
    (first.all_terms_count = Some 1 && match first.hits with
     | [ Fact_hit (_, fact) ] -> String.equal notice fact.fact_id
     | _ -> false);
  let capture positions =
    let memory = `Assoc (("all_terms_positions", `List (List.map (fun n -> `Int n) positions))
      :: List.remove_assoc "all_terms_positions" (Json.to_assoc page)) in
    Reader.captured ~input ~payload:(`Assoc (("workspace_memory", memory)
      :: List.remove_assoc "workspace_memory" (Json.to_assoc payload)))
  in
  check bool "the partial first row remains linked to its own evidence" true
    (match Reader.captured ~input ~payload with
     | Some (Search_page { facts = { matched_terms = Matched ["결항"]; row = { fact; _ }; _ } :: _; _ }) ->
       fact.fact_id = notice
     | Some _ | None -> false);
  List.iter (fun positions ->
    check bool "inconsistent recorded coverage cannot attest the return" true
      (Option.is_none (capture positions))) [[0]; [full; full]; [List.length rows]; []; [-1]]
;;

(* The reader has more matches than fit even on the largest page.
   A private collection reverses the two frequencies for its owner only. *)
let test_rank_resources_before_pagination () =
  with_workspace @@ fun base_path ->
  let module Index = Masc.World_memory_index in
  let module Search = Masc.World_memory_search in
  let entry keeper term i : Index.input =
    let entry_id = Printf.sprintf "%s-%d" keeper i in
    { entry_id; kind = Wiki_page; title = "항만 운항 공지"
    ; uri = "masc://keepers/" ^ keeper ^ "/notes/" ^ entry_id
    ; summary = term ^ " 관련 항로와 담당자 연락처를 확인하세요."
    ; facets = ["안내문"]; sha256 = None }
  in
  let alert = entry keeper_name "결항안내" Search.max_limit in
  let regular = List.init Search.max_limit (entry keeper_name "안개지연") in
  let private_rows = List.init (2 * Search.max_limit) (entry "writer" "결항안내") in
  let sync now inputs =
    ignore (Index.sync ~base_path ~now ~actor:keeper_name ~unread:[] inputs |> world)
  in
  let page label reads_keeper =
    let start = Sys.time () in
    let result = world (Search.find ~base_path ~reads_keeper ~query:"안개지연 결항안내"
      ~limit:Search.max_limit) in
    Printf.eprintf "World resource lookup (%s): %d matches, %.3f ms CPU\n%!"
      label result.total_matches ((Sys.time () -. start) *. 1000.);
    let hits = List.map (function
      | Search.Resource_hit hit -> hit.target_id, hit.score
      | Search.Fact_hit _ -> fail "no fact in this resource index") result.hits in
    check int "the page is full" Search.max_limit (List.length hits);
    hits, result.total_matches
  in
  let visible = String.equal keeper_name in
  sync 1. (alert :: regular);
  let before, count = page "only visible resources stored" visible in
  check string "rare visible notice leads" alert.entry_id (fst (List.hd before));
  check int "one visible match beyond the page" (Search.max_limit + 1) count;
  sync 2. (alert :: regular @ private_rows);
  let broader, total = page "all sources granted" (Fun.const true) in
  check int "all resources match for a shared reader" (count + List.length private_rows) total;
  check bool "the formerly common notices now fill the first page" true
    (List.for_all (fun (id, _) ->
       List.exists (fun (row : Index.input) -> row.entry_id = id) regular) broader);
  let restricted = page "private resources hidden" visible in
  check bool "every public ID, score and count matches the isolated corpus"
    true (restricted = (before, count))
;;

let test_same_id_new_kind_and_stale_index () =
  with_workspace @@ fun base_path ->
  let module Index = Masc.World_memory_index in
  let fact_id = publish base_path "writer" 1. "Harbour beacon lit" in
  let entry : Index.input =
    { entry_id = fact_id; kind = Wiki_page; title = "Tide guide"
    ; uri = "masc://wiki/harbour"; summary = "Obsolete timetable"
    ; facets = ["sunrise"]; sha256 = None } in
  let lookup term = `Assoc ["query", `String term] in
  let matches term = read base_path (lookup term) |> items "matches" in
  let only term = match matches term with
    | [row] -> row
    | _ -> failf "expected exactly one result for %s" term in
  ignore (Index.put ~base_path ~now:2. ~actor:keeper_name entry |> world);
  check string "the resource is indexed" "wiki_page" (field "entry_type" (only "Obsolete"));
  let changed =
    {entry with kind = Mcp_resource; summary = "Revised harbour timetable"; facets = ["sunset"; "AP"]}
  in
  ignore (Index.sync ~base_path ~now:3. ~actor:keeper_name ~unread:[] [changed] |> world);
  check bool "the earlier body and facet are gone" true
    (matches "Obsolete" = [] && matches "sunrise" = []);
  check string "only the new resource kind remains" "mcp_resource" (field "entry_type" (only "timetable"));
  check bool "an indexed resource never has World fact links" false
    (List.mem_assoc "conflicting_fact_ids" (Json.to_assoc (only "timetable")));
  check (list string) "matching IDs in separate namespaces still yield two documents"
    ["mcp_resource"; "world_fact"]
    (matches "harbour" |> List.map (field "entry_type") |> List.sort String.compare);
  check (list string) "a trigram and a short facet on distinct rows with the same ID"
    ["mcp_resource"; "world_fact"]
    (matches "beacon AP" |> List.map (field "entry_type") |> List.sort String.compare);
  check string "no trigram hit still allows the short facet" "mcp_resource"
    (field "entry_type" (only "absent AP"));
  let evidence term =
    matches term
    |> List.map (fun hit ->
      field "entry_type" hit, items "matched_terms" hit |> List.map Json.to_string)
    |> List.sort compare
  in
  check (list (pair string (list string))) "literal matches stay attached to each namespace"
    [ "mcp_resource", [ "ap"; "TIDE" ]; "world_fact", [ "beacon" ] ]
    (evidence "beacon ap AP TIDE absent");
  check (list (pair string (list string))) "a short name inside a longer word is absent"
    [ "mcp_resource", [ "timetable" ] ] (evidence "ti timetable");
  ignore (Index.sync ~base_path ~now:4. ~actor:keeper_name ~unread:[] [] |> world);
  check bool "pruning the resource removes its body" true (matches "timetable" = []);
  let hit = only "beacon" in
  let fact = Json.member "fact" (read base_path (detail fact_id)) in
  check string "the distinct World fact survives both operations" fact_id (field "target_id" hit);
  List.iter (fun key ->
    check int key Json.(fact |> member key |> to_int) Json.(hit |> member key |> to_int))
    ["revision"; "updated_seq"];
  let guide = {entry with entry_id = "wiki:port"; summary = "Tugboat schedule ZX"} in
  let sync now unread inputs =
    Index.sync ~base_path ~now ~actor:keeper_name ~unread inputs |> world in
  let _, _, original, _ = sync 5. [] [changed; guide] in
  let cursor () =
    Masc.World_memory_db.read ~base_path Masc.World_memory_db.cursor |> world |> Option.get in
  let before = cursor () in
  let module Sqlite = Masc_sqlite3.Sqlite3 in
  let alter_index sql =
    let db = Sqlite.db_open (Masc.World_memory_db.db_path ~base_path) in
    Fun.protect ~finally:(fun () -> ignore (Sqlite.db_close db : bool)) (fun () ->
      let rc = Sqlite.exec db sql in
      if not (Sqlite.Rc.is_success rc) then fail (Sqlite.errmsg db))
  in
  let guide_copies () =
    Masc.World_memory_db.read ~base_path (fun db ->
      Masc.World_memory_db.Sql.rows db ~operation:"read guide copies"
        "SELECT rowid FROM world_memory_fts WHERE entry_type = 'wiki_page' AND target_id = ?1"
        [Sqlite.Data.TEXT guide.entry_id] (fun stmt -> Ok (Sqlite.column_int stmt 0)))
    |> world |> Option.get |> List.length
  in
  let guide_hit query =
    let module Search = Masc.World_memory_search in
    let page = world (Search.find ~base_path ~reads_keeper:(Fun.const true) ~query ~limit:1) in
    match page.hits with
    | [ Search.Resource_hit hit ] when hit.target_id = guide.entry_id -> hit.score, page.total_matches
    | _ -> failf "only the guide contains %s" query
  in
  let guide_scores () = List.map guide_hit ["ZX"; "Tugboat"; "Tugboat ZX"] in
  let ranked = guide_scores () in
  alter_index
    "INSERT INTO world_memory_fts(entry_type,target_id,title,body,facets) \
         SELECT entry_type,target_id,title,body,facets FROM world_memory_fts WHERE entry_type = 'mcp_resource'";
  check bool "a second copy of a miss cannot inflate the corpus" true (guide_scores () = ranked);
  alter_index
    "INSERT INTO world_memory_fts(entry_type,target_id,title,body,facets) \
         SELECT entry_type,target_id,title,body,facets FROM world_memory_fts WHERE entry_type = 'wiki_page'";
  check bool "a second copy of a match cannot change its frequency" true (guide_scores () = ranked);
  alter_index
    "INSERT INTO world_memory_fts(entry_type,target_id,title,body,facets) \
         SELECT entry_type,target_id,title,'Misdirected beacon',facets \
         FROM world_memory_fts WHERE entry_type = 'world_fact'; \
         DELETE FROM world_memory_fts WHERE entry_type = 'mcp_resource'";
  let page = read base_path (lookup "Tugboat") in
  check (list string) "one place before the index refresh" [guide.entry_id]
    (List.map (field "target_id") (items "matches" page));
  check int "one document in the total" 1 Json.(page |> member "total_matches" |> to_int);
  check int "one document covers the query" 1 Json.(page |> member "all_terms_count" |> to_int);
  check int "the read did not repair the index" 2 (guide_copies ());
  let refused = Reader.handle ~keeper_name ~base_path ~args:(lookup "beacon") in
  check bool "a valid copy cannot hide a stale copy carrying the same revision" true
    (refused.disposition = Tool_result.Failed Tool_result.Dependency_unavailable
     && not (String_util.contains_substring refused.raw_output "Misdirected"));
  let hidden = world (Masc.World_memory_search.find ~reads_keeper:(Fun.const false)
      ~base_path ~query:"beacon" ~limit:5) in
  check int "a hidden row cannot change the reader's result" 0 hidden.total_matches;
  check string "the actual fact remains readable" "Harbour beacon lit"
    (field "claim" (Json.member "fact" (read base_path (detail fact_id))));
  let repaired now =
    (* Keep the unread guide. All authoritative rows are unchanged. *)
    let written, removed, digest, changed_digest = sync now [guide.entry_id] [changed] in
    check bool "repair has no semantic change" true
      (written = 0 && removed = 0 && not changed_digest
       && digest.digest_revision = original.digest_revision && cursor () = before);
    check string "restored from the fact" "Harbour beacon lit" (field "body" (only "beacon"));
    check bool "stale words have no match" true (matches "Misdirected" = []);
    check string "restored the distinct resource" "mcp_resource" (field "entry_type" (only "timetable"));
    check int "the refresh retired the extra search row" 1 (guide_copies ());
    check string "one copy of the unread guide" guide.entry_id (field "target_id" (only "Tugboat"))
  in
  repaired 6.;
  repaired 7.;
  (* An older reader must not silently discard a kind it cannot interpret.
     Even the authoritative removals staged by the batch must roll back. *)
  alter_index
    "INSERT INTO world_memory_fts(entry_type,target_id,title,body,facets) \
     VALUES ('unrecognized','new-kind','heading','other document','')";
  let unknown = Reader.handle ~keeper_name ~base_path ~args:(lookup "document") in
  check bool "unknown storage data stays out of the tool failure" true
    (unknown.disposition = Tool_result.Failed Tool_result.Dependency_unavailable
     && not (String_util.contains_substring unknown.raw_output "unrecognized")
     && not (String_util.contains_substring unknown.raw_output "new-kind"));
  check bool "unknown format refuses the refresh" true
    (Result.is_error (Index.sync ~base_path ~now:8. ~actor:keeper_name ~unread:[] []));
  check int "no sequence consumed by failed reconciliation" before (cursor ());
  let entries = read base_path index |> items "index" in
  check (list string) "the authoritative entries survived the failed prune"
    (List.sort String.compare [guide.entry_id; changed.entry_id])
    (List.map (field "entry_id") entries |> List.sort String.compare)
;;

let test_shared_read_confirms_its_audience () =
  with_workspace @@ fun base_path ->
  ignore (publish base_path "writer" 1. "Evening departure");
  let read ~before ~after =
    let authority = ref (Some before) in
    let resolve () = match !authority with
      | None -> Error "cannot verify access"
      | Some allowed -> Ok (fun owner -> allowed && String.equal owner "writer")
    in
    Masc.Workspace_memory_visibility.with_confirmed_reader ~resolve (fun ~reads_keeper ->
      let page = world (Masc.World_memory_search.find ~reads_keeper ~base_path
          ~query:"departure" ~limit:5) in
      authority := after;
      page.total_matches)
  in
  check int "confirmed grant returns the visible page" 1 (read ~before:true ~after:(Some true) |> require);
  check int "confirmed denial omits the private match" 0 (read ~before:false ~after:(Some false) |> require);
  List.iter (fun (before, after) ->
    check bool "scope changed before return, withhold the page and counts" true
      (Result.is_error (read ~before ~after)))
    [ true, Some false; true, None; false, Some true ]
;;

let test_source_identity_is_observed_on_demand () =
  with_workspace @@ fun base_path ->
  let module Types = Masc.Keeper_memory_os_types in
  let module Current = Masc.Keeper_memory_os_current in
  let keeper_id = "writer" in
  let keepers_dir = (Masc.Keeper_memory_writers.binding ~base_path).keepers_dir in
  Fs_compat.mkdir_p keepers_dir;
  let path = Current.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let original = "Internal checklist for the east entrance" in
  let exception_note = "Internal maintenance exception" in
  let source = Types.memory_id_of_claim original in
  let condition = Types.memory_id_of_claim exception_note in
  let save revision claims =
    let origin : Types.origin = { kind = Authored; trace_id = "trace" } in
    let facts = List.map (fun claim -> Types.observed ~origin ~claim ~category:Fact ~now:1.) claims in
    let snapshot : Current.t =
      { revision; updated_at = float_of_int revision
      ; source = { kind = Explicit_write; trace_id = "trace" }
      ; facts
      ; change = { added = facts; removed = []; retained = 0; invalidated = [] } }
    in
    Fs_compat.save_file_atomic_strict path (Yojson.Safe.to_string (Current.to_json snapshot))
    |> require
  in
  save 1 [original; exception_note];
  (* Distinct readings of a single checklist. A second match cannot
     independently establish what the routine check covers. *)
  let routine = publish base_path ~sources:[source] keeper_id 1.
      "Harbour staff inspect the east gate" in
  let conditional = publish base_path ~sources:[source; condition] keeper_id 2.
      "During maintenance inspect both Harbour gates" in
  let check_states routine_states conditional_states =
    let page = read base_path (`Assoc ["query", `String "Harbour"]) in
    check string "a search does not verify these rules" "not_performed"
      (field "semantic_verification" page);
    let hits = items "matches" page in
    check (list string) "both claims survive a change to their shared source"
      (List.sort String.compare [routine; conditional])
      (List.map (field "target_id") hits |> List.sort String.compare);
    let check_fact id states =
      let hit = List.find (fun row -> field "target_id" row = id) hits in
      let opened = read base_path (detail id) in
      check string "a detail lookup does not verify the rule" "not_performed"
        (field "semantic_verification" opened);
      List.iter (fun answer ->
        check (list string) "search and detail follow each original"
          (List.sort String.compare states)
          (items "source_states" answer |> List.map Json.to_string |> List.sort String.compare);
        check bool "the reader gets no private source identity or text" false
          (List.exists (String_util.contains_substring (Yojson.Safe.to_string answer))
             [source; original; condition; exception_note]))
        [hit; opened]
    in
    check_fact routine routine_states;
    check_fact conditional conditional_states
  in
  check_states ["exact_current"] ["exact_current"];
  save 2 [exception_note; "The original checklist has been replaced"];
  check_states ["not_current"] ["not_current"; "exact_current"];
  Fs_compat.save_file path "{broken";
  check_states ["unresolved"] ["unresolved"]
;;

let test_visible_curator_classification_of_world_sources () =
  with_workspace @@ fun base_path ->
  let module Types = Masc.Keeper_memory_os_types in
  let owner = "writer" in
  let source who claim : Ledger.pending_fact =
    { fact = Ledger.Ordinary { keeper_id = who; claim_sha256 = Agent_core_sha256.hex claim }
    ; claim }
  in
  let a = source owner "Doors at eight" and b = source owner "Doors at nine" in
  let sources = [Types.memory_id_of_claim a.claim; Types.memory_id_of_claim b.claim] in
  let id = publish base_path ~sources owner 1. "Timetable for the hall" in
  let save selected assignments =
    Ledger.apply Ledger.empty ~selected assignments
    |> Result.map_error Ledger.apply_error_to_string |> require |> Ledger.save ~base_path |> require
  in
  let assign first second =
    save [a; b] [ { fact = a.fact; decision = first }; { fact = b.fact; decision = second } ]
  in
  let check_page expected =
    let hit = match read base_path (`Assoc ["query", `String "Timetable"]) |> items "matches" with
      | [hit] -> hit
      | [] | _ :: _ :: _ -> fail "missing or repeated World hit"
    in
    let opened = read base_path (detail id) in
    check string "the same World ID remains readable" id
      (Json.member "fact" opened |> field "fact_id");
    List.iter (fun row ->
      check string "current Curator classification" expected (field "curator_sources" row);
      check bool "no private source text, ID or conflict description" false
        (List.exists (String_util.contains_substring (Yojson.Safe.to_string row))
           (a.claim :: b.claim :: "Internal dispute" :: sources)))
      [hit; opened];
    check_conflicts base_path []
  in
  check_page "unresolved";
  assign (Ledger.Create_claim a.claim) (Ledger.Join_new_claim a.fact);
  check_page "one_claim";
  assign (Ledger.Create_claim a.claim) (Ledger.Create_claim b.claim);
  check_page "multiple_claims";
  assign (Ledger.Create_conflict "Internal dispute") (Ledger.Join_new_conflict a.fact);
  check_page "in_conflict";
  let hidden = source "another" "Private source" in
  save [a; b; hidden]
    [ { fact = a.fact; decision = Ledger.Create_conflict "Internal dispute" }
    ; { fact = b.fact; decision = Ledger.Create_claim b.claim }
    ; { fact = hidden.fact; decision = Ledger.Join_new_conflict a.fact } ];
  let calls = ref [] in
  let reads_keeper name =
    calls := name :: !calls;
    String.equal name owner
  in
  let visible = Ledger.read_curator_for_reader ~base_path ~reads_keeper |> require in
  check (list string) "one decision per owner across Curator groups"
    [ "another"; owner ] (List.sort String.compare !calls);
  check bool "a dispute with a hidden member supplies no visible hint" true
    (Ledger.disposition visible a.fact = None && Ledger.conflicts visible = []
     && Option.is_some (Ledger.disposition visible b.fact));
  Fs_compat.save_file (Filename.concat (Ledger.directory ~base_path) "ledger.json") "{broken";
  check_page "unresolved"
;;

let test_permissions_and_active_snapshot () =
  with_workspace @@ fun base_path ->
  let module View = Masc.World_memory_view in
  let module Index = Masc.World_memory_index in
  let other = "writer" in
  let first = publish base_path keeper_name 1. "Tide at noon" in
  let _second = publish base_path keeper_name 2. "Tide at dusk" in
  let _third = publish base_path other 3. "High water" in
  let _fourth = publish base_path other 4. "Low water" in
  let pointing : Index.input =
    { entry_id = "resource:tide"; kind = Mcp_resource; title = "Tide"
    ; uri = "masc://world-memory/facts/" ^ first; summary = "Water level"
    ; facets = [ "keeper:" ^ keeper_name ]; sha256 = None }
  in
  ignore (Index.put ~base_path ~now:5. ~actor:keeper_name pointing |> world);
  let allowed = ref true in
  let decide read =
    let calls = ref [] in
    let reads_keeper owner =
      calls := owner :: !calls;
      !allowed && String.equal owner keeper_name
    in
    let result = read ~reads_keeper in
    check (list string) "one decision per owner across the rows of this projection"
      [ keeper_name; other ] (List.sort String.compare !calls);
    result
  in
  let discover () =
    decide (fun ~reads_keeper ->
      match Ledger.observe ~reads_keeper ~base_path with
      | Ledger.Available { claim_count; ledger_sha256; _ } -> claim_count, ledger_sha256
      | Ledger.Missing -> fail "the World store disappeared"
      | Ledger.Unavailable detail -> fail detail)
  in
  let view () =
    decide (fun ~reads_keeper ->
      match View.read ~reads_keeper ~base_path |> world with
      | View.Available v ->
        let count = List.length v.facts in
        let resources =
          match v.digest with
          | None -> 0
          | Some digest ->
            check int "the digest counts only active facts" count digest.fact_count;
            digest.resource_count
        in
        (count, resources), world v.last_committed_seq
      | View.Missing -> fail "the World view disappeared")
  in
  let active () = Masc.World_memory_snapshot.read ~base_path () |> world in
  let raw = active () in
  let n, hash = discover () in
  check int "both active rows are readable" 2 n;
  let counts, cursor = view () in
  check (pair int int) "the resource can open its target" (2, 1) counts;
  allowed := false;
  check int "a permission change applies without a database commit" 0 (fst (discover ()));
  check bool "a warm active read reused the raw rows across different permissions"
    true (raw == active ());
  check (pair (pair int int) int) "revocation also hides the resource and cursor"
    ((0, 0), 0) (view ());
  allowed := true;
  check (pair int string) "the grant restores the same view" (n, hash) (discover ());
  retire base_path 6. first World.Molted;
  let count, next = discover () in
  check bool "a different connection's commit invalidates the active read" true
    (count = 1 && not (String.equal hash next) && raw != active ());
  let remaining, newer = view () in
  check (pair int int) "a retired fact cannot authorize a resource" (1, 0) remaining;
  check bool "the readable retirement advances the cursor" true (newer > cursor)
;;

let test_briefing_and_librarian_bounds () =
  with_workspace @@ fun base_path ->
  let module Index = Masc.World_memory_index in
  let module Librarian = Masc.World_memory_librarian_index in
  let claim i =
    Printf.sprintf "Evidence %d %s" i (String.concat " " (List.init 220 (fun _ -> "harbour")))
  in
  for i = 1 to 5 do
    ignore (publish base_path ~lifecycle:World.Canonical keeper_name (float_of_int i) (claim i))
  done;
  let sync now topic =
    let item : Index.input =
      { entry_id = "wiki:dock"; kind = World.Wiki_page; title = "Dock guide"
      ; uri = "masc://wiki/dock"; summary = "Public schedules"; facets = [topic]; sha256 = None }
    in
    let _, _, digest, changed =
      Index.sync ~base_path ~now ~actor:keeper_name ~unread:[] [item] |> world
    in
    digest, changed
  in
  let first, _ = sync 6. "schedule" in
  let revised, changed = sync 7. "departure" in
  check bool "changing only an indexed topic publishes the new briefing" true
    (changed && first.digest_sha256 <> revised.digest_sha256
     && String_util.contains_substring revised.rendered "departure");
  let same, changed = sync 8. "departure" in
  check bool "an unchanged index keeps the same digest" true
    (not changed && same.digest_sha256 = revised.digest_sha256);
  let briefing = read base_path (`Assoc ["view", `String "briefing"]) |> Json.member "briefing" in
  check string "the reader sees the revised index" revised.digest_sha256 (field "digest_sha256" briefing);
  let librarian = Librarian.read ~reads_keeper:(String.equal keeper_name) ~base_path |> world |> Option.get in
  List.iter (fun (body, limit) ->
    check bool "the whole envelope fits the consumer's budget" true (String.length body <= limit);
    check bool "the newest claim survives intact and the oldest is omitted" true
      (String_util.contains_substring body (claim 5)
       && not (String_util.contains_substring body (claim 1))))
    [ field "rendered" briefing, Masc.World_memory_digest.max_rendered_bytes
    ; librarian.question_line, Librarian.max_bytes ];
  let limit = Masc.World_memory_digest.max_rendered_bytes in
  let tag = "unabridged-" ^ String.make limit 'z' in
  let oversize, _ = sync 9. tag in
  let shown = read base_path (`Assoc ["view", `String "briefing"]) |> Json.member "briefing" in
  let found = read base_path (`Assoc ["query", `String "unabridged"]) in
  check bool "a long Wiki tag cannot evict claims or escape the briefing limit" true
    (String.length oversize.rendered <= limit
     && String.length (field "rendered" shown) <= limit
     && String_util.contains_substring (field "rendered" shown) (claim 5));
  check (list string) "an omitted tag still locates its page" ["wiki:dock"]
    (items "matches" found |> List.map (field "target_id"))
;;

let test_retired_peers () =
  with_workspace @@ fun base_path ->
  let first = publish base_path keeper_name 1. "Open on Monday" in
  let middle = publish base_path keeper_name 2. "Closed on Monday" in
  let last = publish base_path keeper_name 3. "Open every day" in
  link base_path 4. first World.Refines middle;
  link base_path 5. middle World.Supersedes last;
  check_conflicts base_path [];
  let peers () = conflicting_ids base_path "Closed" middle in
  check (list string) "supersession and refinement alone are not conflicts" [] (peers ());
  let monday limit =
    let module Search = Masc.World_memory_search in
    let page = Search.find ~base_path ~reads_keeper:(Fun.const true) ~query:"Monday" ~limit |> world in
    check int "the same two Monday facts match before pagination" 2 page.total_matches;
    List.map (function
      | Search.Fact_hit (hit, fact) -> fact.fact_id, hit.conflicting_fact_ids
      | Search.Resource_hit _ -> fail "unexpected Monday resource") page.hits
  in
  let order = monday 2 |> List.map fst in
  check (list string) "the daily rule is outside the matches"
    (List.sort String.compare [first; middle]) (List.sort String.compare order);
  link base_path 6. first World.Contradicts middle;
  link base_path 7. middle World.Contradicts last;
  check_conflicts base_path [first, middle; middle, last];
  check (list string) "both active peers are named" (List.sort String.compare [first; last]) (peers ());
  let links = [first, [middle]; middle, List.sort String.compare [first; last]] in
  List.iter (fun limit ->
    let expected = List.take limit order |> List.map (fun id -> id, List.assoc id links) in
    check (list (pair string (list string))) "each page keeps rank and off-page or nonmatching peers"
      expected (monday limit)) [1; 2];
  retire base_path 8. first World.Superseded;
  check_conflicts base_path [middle, last];
  check (list string) "a superseded conflict cannot cast doubt on a current hit" [last] (peers ());
  let remaining = read base_path (detail middle) |> items "edges" in
  check (list (pair (pair string string) string)) "only links to the active peer remain"
    [ (middle, last), World.edge_kind_to_string World.Supersedes
    ; (middle, last), World.edge_kind_to_string World.Contradicts ]
    (List.map (fun edge -> endpoints edge, field "kind" edge) remaining);
  retire base_path 9. last World.Molted;
  check_conflicts base_path [];
  check (list string) "no remaining conflicts" [] (peers ());
  List.iter (fun id ->
    check bool "a retired ID no longer opens" false
      Json.(read base_path (detail id) |> member "found" |> to_bool)) [first; last];
  let current = read base_path (detail middle) in
  check bool "the remaining endpoint still opens" true Json.(current |> member "found" |> to_bool);
  check pairs "active detail omits connections to both retired peers" []
    (items "edges" current |> List.map endpoints);
  (match Masc.World_memory_snapshot.read_fact_with_edges ~reads_fact:(Fun.const true) ~base_path ~fact_id:middle () |> world with
   | Some (_, []) -> ()
   | Some (_, _ :: _) | None -> fail "an unscoped active read disagrees about retired peers");
  match Masc.World_memory_snapshot.read_fact_with_edges ~reads_fact:(Fun.const true) ~base_path ~fact_id:middle ~include_inactive:true () |> world with
  | Some (_, edges) -> check int "historical reads retain all four edges" 4 (List.length edges)
  | None -> fail "historical read lost the fact"
;;

let test_curator_and_corrupt_world () =
  with_workspace @@ fun base_path ->
  let side claim : Ledger.pending_fact =
    { Ledger.fact = Ledger.Ordinary { keeper_id = keeper_name;
        claim_sha256 = Agent_core_sha256.hex claim }; claim }
  in
  let opens = side "Open on Fridays" and closes = side "Closed on Fridays" in
  let assignments : Ledger.assignment list =
    [ { fact = opens.fact; decision = Ledger.Create_conflict "Friday opening hours" }
    ; { fact = closes.fact; decision = Ledger.Join_new_conflict opens.fact } ]
  in
  Ledger.apply Ledger.empty ~selected:[ opens; closes ] assignments
  |> Result.map_error Ledger.apply_error_to_string |> require |> Ledger.save ~base_path |> require;
  let counts = read base_path inventory in
  check int "one Curator group" 1 Json.(counts |> member "conflict_count" |> to_int);
  let curator_id =
    match read base_path index |> items "conflicts" with
    | [group] -> field "id" group
    | _ -> fail "expected the Curator group"
  in
  let focused = read base_path conflicts in
  check (list string) "the Curator group is available without reading claims" [curator_id]
    (List.map (field "id") (items "conflicts" focused));
  check bool "the Curator conflict view omits claims" true (Json.member "claims" focused = `Null);
  let group = read base_path (detail curator_id) in
  check string "Curator IDs still open a group" "conflict" (field "kind" group);
  check int "both Curator members" 2 (items "members" group |> List.length);
  let a = publish base_path keeper_name 1. "Open at nine" in
  let b = publish base_path "writer" 2. "Open at noon" in
  let c = publish base_path keeper_name 2.5 "The clinic is upstairs" in
  let guide : Masc.World_memory_index.input =
    { entry_id = a; kind = Wiki_page; title = "Route to the office"
    ; uri = "masc://wiki/guide"; summary = "Directions"; facets = []; sha256 = None } in
  ignore (Masc.World_memory_index.put ~base_path ~now:2.7 ~actor:keeper_name guide |> world);
  check_conflicts base_path [];
  link base_path 3. a World.Contradicts b;
  let module Sqlite = Masc_sqlite3.Sqlite3 in
  let change_storage sql =
    let db = Sqlite.db_open (Masc.World_memory_db.db_path ~base_path) in
    Fun.protect ~finally:(fun () -> ignore (Sqlite.db_close db : bool)) (fun () ->
      let rc = Sqlite.exec db sql in
      if not (Sqlite.Rc.is_success rc) then fail (Sqlite.errmsg db))
  in
  let unaffected () =
    let guide = read base_path (`Assoc ["query", `String "directions"]) |> items "matches" in
    check (list (pair string string)) "the resource shares an ID but has no fact links"
      ["wiki_page", a] (List.map (fun row -> field "entry_type" row, field "target_id" row) guide);
    check (list string) "an unrelated fact remains readable" [] (conflicting_ids base_path "clinic" c)
  in
  change_storage "INSERT INTO world_edges SELECT from_fact_id, from_fact_id, kind, reason, created_seq FROM world_edges";
  unaffected ();
  check_conflicts base_path [a, b];
  check (list string) "a legacy self-link neither masks the peer nor claims a second one"
    [b] (conflicting_ids base_path "nine" a);
  check bool "legacy links do not block the storage preflight" true
    (List.for_all (fun (_, result) -> Result.is_ok result)
       (Masc.World_memory_rows.check ~base_path |> world));
  change_storage "UPDATE world_edges SET kind = 'unreadable-sentinel' WHERE from_fact_id <> to_fact_id";
  unaffected ();
  let search reads_keeper limit =
    Masc.World_memory_search.find ~reads_keeper ~base_path ~query:"nine" ~limit |> world
  in
  check bool "a damaged relation to a hidden fact cannot influence the reader's answer" true
    (match (search (String.equal keeper_name) 1).hits with
     | [Masc.World_memory_search.Fact_hit ({ conflicting_fact_ids = []; _ }, fact)] -> fact.fact_id = a
     | _ -> false);
  let counted = search (Fun.const true) 0 in
  check bool "a count does not attest the links of unreturned facts" true
    (counted.total_matches = 1 && counted.hits = []);
  let mixed limit =
    Masc.World_memory_search.find ~reads_keeper:(Fun.const true) ~base_path ~query:"clinic open" ~limit in
  let page = mixed 1 |> world in
  check bool "a damaged match beyond the first page does not hide the clinic" true
    (page.total_matches = 3 && match page.hits with
      | [Masc.World_memory_search.Fact_hit (_, fact)] -> String.equal c fact.fact_id
      | _ -> false);
  (match mixed 2 with
   | Error (Masc.World_memory_db.Invalid_state _) -> ()
   | Ok _ | Error (Db_unavailable _) -> fail "widening to an unverifiable endpoint must fail");
  List.iter (fun args ->
    let result = Reader.handle ~keeper_name ~base_path ~args in
    check bool "a bad link on either returned fact fails without exposing the stored value" true
      (result.disposition = Tool_result.Failed Tool_result.Dependency_unavailable
       && not (String_util.contains_substring result.raw_output "unreadable-sentinel")))
    [inventory; index; conflicts; detail a; `Assoc ["query", `String "nine"]; `Assoc ["query", `String "noon"]]
;;

let profile_relations () =
  let module Db = Masc.World_memory_db in
  let module Facts = Masc.World_memory_facts in
  let module Search = Masc.World_memory_search in
  let actor = "writer" and hidden = "withheld" and now = 100. in
  let reads_keeper = String.equal actor in
  let exercise size = with_workspace @@ fun base_path ->
    let write f = Db.write ~base_path ~actor ~now (fun db -> f db; Ok ()) |> world in
    let keep i = i mod 7 <> 1 in
    let visible = List.init size Fun.id |> List.filter keep |> List.length in
    let claim i =
      Printf.sprintf "전체기록 %06d %s" i (if i = 0 then "남쪽갑문" else "운항일지") in
    let ids = Array.init size (fun i -> World.fact_id_of_claim ~scope:(World.Shared "workspace") ~claim:(claim i)) in
    let peers = Hashtbl.create size in
    Array.iter (fun id -> Hashtbl.add peers id []) ids;
    write (fun db ->
      Array.iteri (fun i fact_id ->
        let keeper_id = if keep i then actor else hidden in
        let provenance = World.Proposed_by { keeper_id; source_fact_ids = ["item"]; board_threads = [] } in
        let fact = Masc.World_memory_write.fact ~scope:"workspace" ~claim:(claim i)
            ~facets:[] ~provenance |> require in
        ignore (Facts.put_on db ~fact_id ~actor:keeper_id ~now ~category:Fact ~lifecycle:Working fact |> world)) ids);
    let reason = String.make 200 'a' in
    let connect db delta =
      let kind = if delta = 1 || delta = 4 then World.Contradicts else World.Refines in
      Array.iteri (fun i from_fact_id ->
        let j = (i + delta) mod size in
        let to_fact_id = ids.(j) in
        ignore (Facts.add_edge_on db ~actor ~now ~from_fact_id ~to_fact_id ~kind ~reason |> world);
        if kind = World.Contradicts && keep i && keep j then (
          let add a b = Hashtbl.replace peers a (b :: Hashtbl.find peers a) in
          add from_fact_id to_fact_id; add to_fact_id from_fact_id)) ids
    in
    let queries =
      [ "one", "남쪽갑문", 5, 1; "page", "전체기록", 5, visible;
        "count", "전체기록", 0, visible; "missing", "북쪽갑문", 5, 0 ] in
    let order = Hashtbl.create 4 in
    let measure degree pass (key, query, limit, total) =
      let run find =
        let bytes = Gc.allocated_bytes () and clock = Unix.gettimeofday () and cpu = Sys.time () in
        let page = find ~reads_keeper ~base_path ~query ~limit |> world in
        let time = Unix.gettimeofday () -. clock and elapsed = Sys.time () -. cpu in
        let allocated = Gc.allocated_bytes () -. bytes in
        page, time *. 1000., elapsed *. 1000., allocated
      in
      let before_first = pass mod 2 = 0 in
      let baseline, revised =
        if before_first then (let old = run Search.Before.find in old, run Search.find)
        else (let current = run Search.find in run Search.Before.find, current) in
      let expected, before_ms, before_cpu, before_bytes = baseline in
      let page, after_ms, after_cpu, after_bytes = revised in
      if page <> expected then failf "a page changed, including its scores or direct opponents: %s" key;
      if page.total_matches <> total || List.length page.hits <> min total limit then
        failf "wrong page for %s (%d/%d, expected %d)" key (List.length page.hits) page.total_matches total;
      let count = ref 0 in
      let identity = List.map (function
        | Search.Resource_hit _ -> fail "unexpected resource"
        | Search.Fact_hit (hit, fact) ->
          let expected = Hashtbl.find peers fact.fact_id |> List.sort_uniq String.compare in
          if expected <> hit.conflicting_fact_ids then fail "wrong number, order or visibility of direct peers";
          count := !count + List.length expected;
          fact.fact_id) page.hits in
      (match Hashtbl.find_opt order key with
       | None -> Hashtbl.add order key identity
       | Some first when first = identity -> ()
       | Some _ -> fail "adding edges changed the ranked page");
      if pass > 0 then
        Printf.eprintf "EDGE_PAIR,%d,%d,%s,%d,%d,%d,%d,%s,%.5f,%.5f,%.0f,%.5f,%.5f,%.0f\n%!"
          size (size * degree) key pass total (List.length identity) !count
          (if before_first then "before" else "after")
          before_ms before_cpu before_bytes after_ms after_cpu after_bytes
    in
    List.iter (fun (degree, new_steps) ->
      if new_steps <> [] then write (fun db -> List.iter (connect db) new_steps);
      for pass = 0 to 12 do
        List.iter (measure degree pass) (if pass mod 2 = 0 then queries else List.rev queries)
      done) [0, []; 1, [1]; 4, [2;3;4]]
  in
  List.iter exercise [128; 2000]
;;

let () =
  run "Keeper shared memory reads"
    [ "conflicts",
      [ test_case "read a page with a fixed authority as links accumulate" `Quick profile_relations
      ; test_case "Curator source groups and conflicts remain separate from World edges" `Quick
          test_visible_curator_classification_of_world_sources
      ; test_case "visible term coverage" `Quick test_term_coverage_and_privacy
      ; test_case "visible literal evidence ranks independently of stem relatives" `Quick
          test_spelling_before_stemming
      ; test_case "term coverage follows ranked hits across a page" `Quick test_coverage_does_not_override_rank
      ; test_case "a reply keeps the words searched at the time" `Quick test_recorded_search_words
      ; test_case "trigram frequency excludes private resources before pagination" `Quick
          test_rank_resources_before_pagination
      ; test_case "a new resource kind replaces its index row and stale text cannot borrow a revision"
          `Quick test_same_id_new_kind_and_stale_index
      ; test_case "reader decisions still hold at the end of a search" `Quick
          test_shared_read_confirms_its_audience
      ; test_case "original claim changes and unavailable evidence reach search and detail" `Quick
          test_source_identity_is_observed_on_demand
      ; test_case "the same rows observe new rights and committed retirements" `Quick
          test_permissions_and_active_snapshot
      ; test_case "a changed index reaches both bounded memory readers" `Quick
          test_briefing_and_librarian_bounds
      ; test_case "open both facts from the index" `Quick test_open_both_sides
      ; test_case "recover a full World ID from a search" `Quick test_recover_a_world_id
      ; test_case "retired endpoints leave active reads" `Quick test_retired_peers
      ; test_case "Curator groups and unreadable World edges" `Quick test_curator_and_corrupt_world
      ] ]
;;
