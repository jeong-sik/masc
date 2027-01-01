module Index = Masc.Keeper_memory_search_index

let probes limit = List.map (fun (owner, text) -> { Index.owner; text; limit })

let with_rankings ~texts f =
  Index.with_excluding_owners ~texts ~subject_position:(fun _ -> None) (fun ~rank ->
    let collect queries =
      rank ~selected:0 ~init:[] ~visit:(fun rows () hits -> hits :: rows) (List.map (fun q -> (), q) queries)
      |> Result.map List.rev
    in
    f ~rank:collect)

let ranks ~queries texts =
  match Index.rank_many ~queries texts with
  | Ok rows -> rows
  | Error error -> Alcotest.fail (Index.error_to_string error)

(* Keep the shown peers stable as the subject set grows. Compare the
   projection with fresh, uncapped queries at every prefix, including
   when storage order and score order disagree. *)
let test_unshown_matches_across_selections () =
  let inspect (text, lookups) limit ~outside sources =
    let sources = match outside with
      | None -> sources
      | Some statement -> sources @ [None, ("other", statement)] in
    let subjects = Array.of_list (List.map fst sources) in
    let subject_position i = subjects.(i) in
    let texts = List.map snd sources in
    let query limit = [(), { Index.owner = "own"; text; limit }] in
    let collect ~rank =
      let visit _ () page = Some page in
      rank ~selected:1 ~init:None ~visit (query limit)
    in
    let page, stats = Index.with_neighbor_pages ~texts ~subject_position collect in
    Alcotest.(check int) "one ranking yields the complete observation" 1 stats.queries_executed;
    Alcotest.(check int) "only the trigram page needs an unscored lookup"
      lookups stats.eligibility_lookups;
    let page = match page with
      | Ok (Some page) -> page
      | Ok None -> Alcotest.fail "no visit"
      | Error error -> Alcotest.fail (Index.error_to_string error)
    in
    let fresh ~rank =
      for selected = 1 to 4 do
        let visit _ () hits = hits in
        match rank ~selected ~init:[] ~visit (query (List.length texts)) with
        | Error error -> Alcotest.fail (Index.error_to_string error)
        | Ok hits ->
          Alcotest.(check (list (pair int (float 0.)))) "same leading peers and scores"
            (List.take limit hits) page.hits;
          Alcotest.(check bool) "a later match survives exactly as long as a fresh lookup says"
            (List.length hits > limit) (Index.Remainder.has_more ~selected page.remainder)
      done
    in
    let (), _ = Index.with_excluding_owners ~texts ~subject_position fresh in
    Alcotest.(check bool) "only the outside peer remains beyond the page"
      (Option.is_some outside) (Index.Remainder.has_more ~selected:4 page.remainder)
  in
  List.iter (fun ((text, _) as case) ->
      let own = None, ("own", text) in
      let pending statement i = Some i, (string_of_int i, statement) in
      let mixed = List.map (pending text) [0; 2; 1; 3] @ [own] in
      let decreasing = own :: List.map (pending text) [3; 2; 1; 0] in
      (* The shorter outside peers rank first even though inserted last.
         The first unshown hit leaves before the last pending match. *)
      let increasing = List.init 4 (pending (text ^ " report")) in
      List.iter (fun limit ->
        let peers = List.init limit (fun _ -> None, ("peer", text)) in
        let ascending = increasing @ (own :: peers) in
        inspect case limit ~outside:None (peers @ mixed);
        inspect case limit ~outside:(Some text) (peers @ mixed);
        inspect case limit ~outside:None (peers @ decreasing);
        inspect case limit ~outside:None ascending;
        inspect case limit ~outside:(Some (text ^ " report for the next shift")) ascending) [1; 3])
    ["berthing", 1; "계류", 0; "berthing 계류", 0]

let test_no_redundant_eligibility_lookup () =
  let texts = ["first", "berthing"; "second", "berthing"; "third", "berthing"] in
  let subject_position = function 2 -> Some 2 | 1 -> Some 1 | _ -> None in
  let collect ~rank =
    let query owner limit = (), { Index.owner; text = "berthing"; limit } in
    let visit acc () (page : Index.page) =
      (List.map fst page.hits, Index.Remainder.has_more ~selected:1 page.remainder) :: acc
    in
    rank ~selected:1 ~init:[] ~visit [query "first" 1; query "reader" 2; query "reader" 3]
  in
  let result, stats = Index.with_neighbor_pages ~texts ~subject_position collect in
  let rows = match result with
    | Ok rows -> List.rev rows
    | Error error -> Alcotest.fail (Index.error_to_string error)
  in
  Alcotest.(check (list (pair (list int) bool))) "overflow lasts through the page or is absent"
    [[1], true; [0; 1], true; [0; 1; 2], false] rows;
  Alcotest.(check int) "every expression ranked" 3 stats.queries_executed;
  Alcotest.(check int) "no separate eligibility reads" 0 stats.eligibility_lookups

let test_many_queries_share_one_snapshot () =
  let texts =
    [ "The report has twelve pages"
    ; "배포는 금요일에 끝났습니다"
    ; "The report has ten pages" ]
  in
  let queries = ["report pages"; "금요일"; ""; "nonsense-nomatch"] in
  let rows = ranks ~queries texts in
  Alcotest.(check int) "one result per query" (List.length queries) (List.length rows);
  List.iter2
    (fun query many ->
       match Index.rank ~query texts with
       | Ok one -> Alcotest.(check (list int)) ("same ranking: " ^ query)
                     (List.map fst one) (List.map fst many)
       | Error error -> Alcotest.fail (Index.error_to_string error))
    queries rows;
  Alcotest.(check (list int)) "Korean trigram query finds its source"
    [1] (List.map fst (List.nth rows 1));
  Alcotest.(check (list int)) "blank query does not select neighbors"
    [] (List.map fst (List.nth rows 2))

let test_owner_filter_and_index_cost () =
  let texts = ["writer", "The report has twelve pages";
               "writer", "The report has eleven pages";
               "reviewer", "The report has ten pages"] in
  let query = ["writer", "report pages"] in
  match Index.rank_many_excluding_owners ~queries:query ~texts ~max_results:1 with
  | Error error -> Alcotest.fail (Index.error_to_string error)
  | Ok (ranked, stats) ->
    Alcotest.(check (list int)) "SQL excludes the query's Keeper before limiting"
      [2] (List.map fst (List.hd ranked));
    Alcotest.(check int) "one table for the batch" 1 stats.index_builds;
    Alcotest.(check int) "each source inserted once" 3 stats.indexed_rows;
    Alcotest.(check int) "one nonblank query" 1 stats.queries_executed;
    (match Index.rank_many_excluding_owners ~queries:query ~texts ~max_results:0 with
     | Ok (_, empty_stats) ->
       Alcotest.(check int) "zero neighbors build no table" 0 empty_stats.index_builds
     | Error error -> Alcotest.fail (Index.error_to_string error))

(* An indexed phrase with the same hit counts lets SQLite score the
   same documents. Exercise both the direct and batched index. *)
let test_short_term_bm25 () =
  let rank query rows =
    match Index.rank ~query rows with
    | Ok hits -> hits
    | Error error -> Alcotest.fail (Index.error_to_string error)
  in
  let same ~short ~indexed ~matches rows =
    let reference = rank indexed rows in
    Alcotest.(check int) "one SQLite hit per matching document" matches (List.length reference);
    let check = Alcotest.(check (list (pair int (float Float.epsilon)))) in
    check "short word has the native BM25 order and scores" reference (rank short rows);
    let texts = List.map (fun row -> "keeper", row) rows in
    let batch, _ = with_rankings ~texts (fun ~rank ->
      rank (probes (List.length rows) ["reader", short])) in
    match batch with
    | Ok [hits] -> check "shared postings have the same scores" reference hits
    | Ok _ -> Alcotest.fail "expected one query"
    | Error error -> Alcotest.fail (Index.error_to_string error)
  in
  List.iter (fun holding ->
    same ~short:"rc" ~indexed:"RC가" ~matches:holding
      (List.init 4 (fun i -> if i < holding then "RC가 rc가 SRC" else "src rc1")))
    [0; 1; 2; 3; 4];
  same ~short:"계류" ~indexed:"계류장" ~matches:3
    ["계류장 부두 안내 이후 다른 항만들도 함께 소개합니다"; "계류장 계류장"; "계류장 야영장";
     "기타"; "다른 안내 사항"; "문의"; "연락처"; "긴 공지에만 나오는 안내"];
  same ~short:"안내문 계류" ~indexed:"안내문 계류장" ~matches:3
    ["계류장 안내문"; "계류장 계류장"; "안내문 제목"; "항구"; "승선"; "출항"];
  (* A case variant can follow a multi-byte character. Reuse the
     counter for misses, two matches and a final single match. *)
  same ~short:"가A" ~indexed:"가A형" ~matches:2
    ["가"; "가a형. 가A형."; "아무것도"; "가A형"; "다른 항목"; "가AB"];
  (* Equivalent term and document frequencies, including a valid and
     several invalid occurrences in the same document. A post-filter on
     already ranked rows cannot achieve this. *)
  same ~short:"cat" ~indexed:"lynx" ~matches:2
    ["concatenate"; "cat cat lynx lynx bobcat"; "cat가 lynx도"; "catalog"; "catch"; "quiet"; "rest"];
  same ~short:"task-1" ~indexed:"west" ~matches:2
    ["task-10"; "subtask-1"; "Task-1, west."; "task-1은 west에"; "task-11"; "other"];
  same ~short:"cat CAT 계류" ~indexed:"lynx lynx 계류장" ~matches:3
    ["a catalog"; "cat lynx"; "wildcat"; "계류장"; "계류장 CAT lynx"; "other"];
  same ~short:"reports" ~indexed:"cedar" ~matches:2
    ["reporting cedar"; "reported report cedar cedar"; "unreported"; "port"; "gate"; "rest"];
  same ~short:"CAFÉ" ~indexed:"forest" ~matches:2
    ["Café forest"; "CAFÉ café forest forest"; "xCAFÉ"; "xcafé"; "gate"; "rest"];
  same ~short:"12" ~indexed:"12항" ~matches:2
    ["A12 120"; "12항. 12항"; "112호"; "12항"; "부록"];
  (* Three overlapping bigrams in the first row and one in the second. *)
  same ~short:"가가" ~indexed:"나나나" ~matches:2
    ["가가가가. 나나나나나"; "가가 나나나"; "대기"; "바다"; "북극성"];
  let tiny = rank "가" ["가"; "가가"; "나"; ""] in
  Alcotest.(check (list int)) "a corpus without trigrams still ranks occurrences"
    [1; 0] (List.map fst tiny);
  Alcotest.(check bool) "finite scores for empty token streams" true
    (List.for_all (fun (_, score) -> Float.is_finite score) tiny);
  let order query rows = List.map fst (rank query rows) in
  Alcotest.(check (list int)) "rare first, ties in source order"
    [3; 0; 1; 2] (order "오늘 야간" ["오늘 기록"; "오늘 준비"; "오늘 공유"; "야간 작업"]);
  Alcotest.(check (list int)) "the same words exchange ranks when the corpus changes"
    [0; 1; 2; 3] (order "오늘 야간" ["오늘 기록"; "야간 준비"; "야간 공유"; "야간 작업"])

(* A workspace-sized batch: enough rows and queries that building and
   querying the table takes a measurable time. *)
let workspace_batch () =
  let texts =
    List.init 4000 (fun i ->
      Printf.sprintf "keeper-%d" (i mod 25),
      Printf.sprintf "fact %d about the report pipeline, release %d and the board" i (i mod 97))
  in
  let queries =
    List.init 25 (fun i -> Printf.sprintf "keeper-%d" i, "report pipeline release board")
  in
  texts, queries

let rank_batch (texts, queries) =
  match Index.rank_many_excluding_owners ~queries ~texts ~max_results:8 with
  | Ok (ranked, _) -> List.map (List.map fst) ranked
  | Error error -> Alcotest.fail (Index.error_to_string error)

let with_pool env f =
  Eio.Switch.run @@ fun sw ->
  let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
  Domain_pool_ref.set pool;
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests f

(* How many times another fiber on the caller's domain ran while one batch
   was being ranked. *)
let ticks_during_rank batch =
  let ticks = ref 0 and stop = ref false in
  Eio.Switch.run @@ fun sw ->
  Eio.Fiber.fork ~sw (fun () ->
    while not !stop do
      incr ticks;
      Eio.Fiber.yield ()
    done);
  Eio.Fiber.yield ();
  let before = !ticks in
  let ranked = rank_batch batch in
  let during = !ticks - before in
  stop := true;
  ranked, during

let test_pool_and_inline_rank_the_same () =
  Eio_main.run @@ fun env ->
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let batch = workspace_batch () in
  let inline = rank_batch batch in
  let pooled = with_pool env (fun () -> rank_batch batch) in
  Alcotest.(check (list (list int))) "pooled ranking equals inline ranking" inline pooled

let test_row_projection_runs_with_sqlite_on_the_worker () =
  Eio_main.run @@ fun env ->
  with_pool env @@ fun () ->
  let caller = Domain.self () in
  let called_on_caller = Atomic.make false in
  let projected = Atomic.make 0 in
  let claim_of text =
    if Domain.self () = caller then Atomic.set called_on_caller true;
    Atomic.incr projected;
    text in
  let run query =
    match Index.rank_by ~query ~claim_of ["release east"; "release west"] with
    | Ok rows -> List.map fst rows
    | Error error -> Alcotest.fail (Index.error_to_string error) in
  Alcotest.(check (list int)) "blank query does not rank" [] (run " ");
  Alcotest.(check int) "blank query avoids projection" 0 (Atomic.get projected);
  Alcotest.(check (list int)) "projected claim finds its original ordinal" [1] (run "west");
  Alcotest.(check int) "each row was projected once" 2 (Atomic.get projected);
  Alcotest.(check bool) "the Keeper domain did not walk the rows" false (Atomic.get called_on_caller)

let test_the_calling_domain_keeps_running () =
  Eio_main.run @@ fun env ->
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let batch = workspace_batch () in
  let _, inline_ticks = ticks_during_rank batch in
  Alcotest.(check int) "inline, the caller's domain runs nothing else" 0 inline_ticks;
  let _, pooled_ticks = with_pool env (fun () -> ticks_during_rank batch) in
  Alcotest.(check bool) "with a pool, other fibers run while the batch is ranked" true
    (pooled_ticks > 0)

let test_one_table_serves_several_rankings () =
  let texts = ["writer", "The report has twelve pages";
               "writer", "The report has eleven pages";
               "reviewer", "The report has ten pages"] in
  let later = ["reviewer", "report pages"; "writer", "twelve pages"] in
  let ok = function Ok rows -> rows | Error error -> Alcotest.fail (Index.error_to_string error) in
  let (first, blank, second), stats =
    with_rankings ~texts (fun ~rank ->
      let first = rank (probes 1 ["writer", "report pages"]) in
      let blank = rank (probes 1 ["reviewer", ""]) in
      first, blank, rank (probes 1 later)) in
  Alcotest.(check (list int)) "the owner filter still precedes the limit" [2]
    (List.map fst (List.hd (ok first)));
  Alcotest.(check (list (list int))) "a blank query selects nothing" [[]]
    (List.map (List.map fst) (ok blank));
  let alone, _ = ok (Index.rank_many_excluding_owners ~queries:later ~texts ~max_results:1) in
  Alcotest.(check (list (list int))) "a later call answers like a batch of its own"
    (List.map (List.map fst) alone) (List.map (List.map fst) (ok second));
  Alcotest.(check int) "one table for every call" 1 stats.index_builds;
  Alcotest.(check int) "each source inserted once" 3 stats.indexed_rows;
  Alcotest.(check int) "every nonblank query counted" 3 stats.queries_executed;
  let mixed, used = with_rankings ~texts (fun ~rank ->
    let query = ["reviewer", "report"] in
    rank (probes 1 query @ probes 2 query @ probes 0 query)) in
  Alcotest.(check (list int)) "one depth cannot enlarge another" [1; 2; 0]
    (List.map List.length (ok mixed));
  Alcotest.(check int) "a zero-depth query did no work" 2 used.queries_executed;
  let _, idle = with_rankings ~texts (fun ~rank -> rank (probes 1 ["writer", ""])) in
  Alcotest.(check int) "calls with no work build no table" 0 idle.index_builds

let test_short_queries_and_pooled_close () =
  let texts =
    [ "writer", "AI pipeline uses DB cache"
    ; "reviewer", "Go service hit 50% load on 가"
    ; "auditor", "DB schema migration C module"
    ]
  in
  let ok = function
    | Ok rows -> rows
    | Error error -> Alcotest.fail (Index.error_to_string error)
  in
  let plain_texts = List.map snd texts in
  let check_hits label query expected_indices =
    let hits = Index.rank ~query plain_texts |> ok |> List.map fst in
    Alcotest.(check (list int)) label expected_indices hits
  in
  check_hits "two-char ASCII query matches case-insensitively" "db" [ 0; 2 ];
  check_hits "one-char query matches exact token" "c" [ 2 ];
  check_hits "one-char UTF-8 Korean query matches" "가" [ 1 ];
  check_hits "wildcard characters are escaped literally" "50%" [ 1 ];
  check_hits "mixed trigram + short term query matches both" "schema db" [ 2; 0 ];
  let excluded =
    Index.rank_many_excluding_owners
      ~queries:
        [ "writer", "db"; "writer", "가"; "writer", "schema db"; "reviewer", "schema db" ]
      ~texts
      ~max_results:2
    |> ok
    |> fst
    |> List.map (List.map fst)
  in
  Alcotest.(check (list (list int)))
    "short and mixed queries honor owner filter"
    [ [ 2 ]; [ 1 ]; [ 2 ]; [ 2; 0 ] ]
    excluded;
  (* Short ASCII word boundaries (#53772): do not match word interiors such as
     "astronomy" for "no", "source"/"SRC" for "RC", or "city" for "CI", while
     preserving Korean suffixes ("RC는", "CI가") and punctuation ("RC-12"). *)
  let boundary_texts =
    [ "writer", "source revalidation"
    ; "writer", "SRC policy"
    ; "writer", "city notes"
    ; "writer", "RC는 보류한다"
    ; "writer", "RC-12 release"
    ; "writer", "CI가 끝났다"
    ; "writer", "The unrelated astronomy claim."
    ; "writer", "Deployment valid candidate."
    ]
  in
  let boundary_plain = List.map snd boundary_texts in
  let check_boundary label query expected =
    let hits = Index.rank ~query boundary_plain |> ok |> List.map fst in
    Alcotest.(check (list int)) label expected hits
  in
  check_boundary "no matching celestial word excludes astronomy interior 'no'"
    "no matching celestial word" [];
  check_boundary "RC keeps Korean suffix and hyphenated token, excludes source/SRC"
    "RC" [ 3; 4 ];
  check_boundary "CI keeps Korean suffix, excludes city interior"
    "CI" [ 5 ];
  let limit_after_boundary =
    Index.rank_many_excluding_owners
      ~queries:[ "other", "RC" ]
      ~texts:boundary_texts
      ~max_results:1
    |> ok
    |> fst
    |> List.map (List.map fst)
  in
  Alcotest.(check (list (list int)))
    "boundary filtering precedes max_results limit" [ [ 3 ] ] limit_after_boundary;
  (* Pooled close path inside Eio_guard *)
  Eio_main.run @@ fun env ->
  Eio_guard.enable ();
  Fun.protect
    ~finally:(fun () ->
      Eio_guard.disable ();
      Domain_pool_ref.clear_for_tests ())
    (fun () ->
       with_pool env (fun () ->
         let res, stats =
           with_rankings ~texts (fun ~rank ->
             rank (probes 2 [ "writer", "db" ]))
         in
         Alcotest.(check (list (list int)))
           "pooled with_excluding_owners short query succeeds"
           [ [ 2 ] ]
           (List.map (List.map fst) (ok res));
         Alcotest.(check int) "one table built under pool" 1 stats.index_builds))

(* Short terms are compared once per index and read again by later queries
   (RFC curator-ranks-each-short-term-once). A query answers the same in a batch
   whose earlier queries filled the table for its terms as in an index of its
   own, and a short term the query holds twice counts twice, as each term of
   the query is a separate test of the row. *)
let test_short_term_rows_are_shared_by_later_queries () =
  let ok = function Ok rows -> rows | Error error -> Alcotest.fail (Index.error_to_string error) in
  let texts =
    [ "writer", "DB cache"
    ; "reviewer", "C module"
    ; "auditor", "DB C link"
    ; "writer", "schema notes for DB"
    ]
  in
  let queries =
    [ "reviewer", "db"; "writer", "db c"; "auditor", "schema db c"; "writer", "c db schema"; "nobody", "db c c" ]
  in
  let alone =
    List.map
      (fun query ->
         Index.rank_many_excluding_owners ~queries:[ query ] ~texts ~max_results:3 |> ok |> fst |> List.hd)
      queries
  in
  let together, stats = with_rankings ~texts (fun ~rank -> rank (probes 3 queries)) in
  let together = ok together in
  Alcotest.(check (list (list (pair int (float 0.0)))))
    "each query answers as in an index of its own" alone together;
  Alcotest.(check int) "one table for the batch" 1 stats.index_builds;
  Alcotest.(check (list int)) "a short term held twice counts twice" [ 2; 1; 0 ]
    (List.map fst (List.nth together 4))

(* [with_excluding_owners] finds the rows of a call's new short terms in one
   walk; [rank_many_excluding_owners] compares each term with each claim. The
   two must answer alike whatever bytes the claims and terms hold. *)
let test_short_terms_looked_up_together_rank_the_same () =
  let ok = function Ok rows -> rows | Error error -> Alcotest.fail (Index.error_to_string error) in
  let texts =
    [ "writer", "DB cache, 50% of a가 나"
    ; "reviewer", "가나다 PR12 ci"
    ; "auditor", "CI가 끝났다. É é a 가a 가A"
    ; "writer", "broken \xEA\xB0 가\xFF나 bytes"
    ; "reviewer", "db\xFFci DB DB가 SRC 가나가나"
    ; "auditor", ""
    ]
  in
  let queries =
    [ "nobody", "db DB ci"
    ; "nobody", "가 나 가나 a가 가A"
    ; "writer", "% 0% . é É"
    ; "nobody", "\xFF \xEA\xB0 가\xFF"
    ; "reviewer", "a cache 다 끝"
    ]
  in
  let alone =
    List.map
      (fun query ->
         Index.rank_many_excluding_owners ~queries:[ query ] ~texts ~max_results:6 |> ok |> fst |> List.hd)
      queries
  in
  let together, _ = with_rankings ~texts (fun ~rank -> rank (probes 6 queries)) in
  Alcotest.(check (list (list (pair int (float 0.0)))))
    "the same rows, scores and order" alone (ok together);
  Alcotest.(check bool) "every query finds a claim" true (List.for_all (fun rows -> rows <> []) alone)

(* Both indexes judge short terms with the same boundary rule (RFC
   curator-ranks-each-short-term-once): the persistent per-Keeper index over
   its rows on each query, the transient one from its per-index memo. Both
   index only the claim, so for the same facts they give the same claims in
   the same order with the same scores. A query with more short terms than a
   SQLite expression could hold answers on both, since neither runs LIKE. *)
let test_transient_ranks_like_the_persistent_index () =
  let dir = Filename.temp_dir "keeper-memory-search-index-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) @@ fun () ->
  let fact claim =
    Masc.Keeper_memory_os_types.observed ~claim ~category:Masc.Keeper_memory_os_types.Fact ~now:1.0
      ~origin:{ kind = Masc.Keeper_memory_os_types.Authored; trace_id = "" }
  in
  let claims =
    [ "AI pipeline uses DB cache"
    ; "Go service hit 50% load on 가"
    ; "DB schema migration C module"
    ; "RC는 보류한다"
    ; "SRC policy"
    ; "RC-12 release DB"
    ; "CI가 끝났다. CI도 성공했다"
    ; "city notes on schema"
    ; "catalog task-10"
    ; "bobcat subtask-1"
    ; "CAT가 task-1을 확인한다"
    ; "cat cat catalog"
    ; "task-11 and task-12"
    ; "gamma deploys on friday"
    ; "redeploys on tuesday"
    ; "CAFÉ by the lake"
    ; "xcafé"
    ; "The operator is responsible for the local ferry terminal and its operation."
    ; "operation"
    ; "suboperator"
    ; "new"
    ; "daily news"
    ]
  in
  let facts = List.map fact claims in
  let keeper_id = "differential" in
  let fail error = Alcotest.fail (Index.error_to_string error) in
  let persistent ?(limit = List.length facts) query =
    (match Index.rank_persistent_for_facts ~keepers_dir:dir ~keeper_id ~query facts with
     | Ok (_ : (int * float) list) -> ()
     | Error error -> fail error);
    match Index.search_persistent ~keepers_dir:dir ~keeper_id ~query ~limit with
    | Ok hits -> List.map (fun (hit : Index.persistent_hit) -> hit.claim, hit.score) hits
    | Error error -> fail error
  in
  let transient query =
    match Index.rank ~query claims with
    | Ok hits -> List.map (fun (ordinal, score) -> List.nth claims ordinal, score) hits
    | Error error -> fail error
  in
  List.iter
    (fun query ->
       Alcotest.(check (list (pair string (float 0.0))))
         ("the persistent scan and the memo agree on " ^ query)
         (persistent query) (transient query))
    [ "db"; "c"; "가"; "50%"; "RC"; "CI"; "no"; "schema db"; "DB rc"; "db c C";
      "migration RC db"; "release 가 CI"; "absent DB"; "absent ZZ"; "schema CI";
      "pipeline service migration 보류한다 policy release 끝났다 notes CI";
      "cat"; "task-1"; "CAT task-1"; "cat cat schema DB"; "task-1 CI"; "ask-1";
      "deploy"; "deployed task-1"; "café"; "CAFÉ deploy"; "operator"; "news";
      "operator deploy"; "OPERATOR operator deployed" ];
  Alcotest.(check (list string)) "stem siblings never crowd an existing word out of a page"
    [List.nth claims 17] (List.map fst (persistent ~limit:1 "operator"));
  Alcotest.(check (list string)) "each channel keeps its own matches, the spelling comes first"
    ["daily news"; "new"] (List.map fst (persistent "news"));
  Alcotest.(check (list string)) "a direct hit shared with the other ranking consumes one slot"
    [List.nth claims 17; "operation"] (List.map fst (persistent ~limit:2 "operator"));
  Alcotest.(check (list string)) "either word can supply an additional hit"
    (List.sort String.compare [List.nth claims 17; "operation"; "gamma deploys on friday"])
    (List.sort String.compare (List.map fst (persistent "operator deploy")));
  Alcotest.(check (list string)) "a related form without a trigram match still answers"
    ["gamma deploys on friday"] (List.map fst (persistent "deployed"));
  Alcotest.(check (list string)) "an interior occurrence cannot remove a Unicode fold"
    ["CAFÉ by the lake"] (List.map fst (persistent "café"));
  Alcotest.(check (list string)) "the page excludes numeric and left-edge collisions before limiting"
    [List.nth claims 10] (List.map fst (persistent ~limit:1 "task-1"));
  Alcotest.(check (list string)) "a short-only hit can win before the page limit"
    [ List.nth claims 6 ] (List.map fst (persistent ~limit:1 "schema CI"));
  Alcotest.(check (list string)) "both terms, the rarer term, then the common one"
    (List.map (List.nth claims) [5; 3; 0; 2]) (List.map fst (persistent "DB rc"));
  let many_short = String.concat " " (List.init 1001 (fun _ -> "db")) in
  Alcotest.(check (list int)) "1001 short terms still favor the shorter DB record" [ 5; 0; 2 ]
    (match Index.rank ~query:many_short claims with
     | Ok hits -> List.map fst hits
     | Error error -> fail error);
  Alcotest.(check (list (pair string (float 0.0))))
    "the persistent index answers 1001 short terms like the transient one"
    (transient many_short) (persistent many_short)

let first_int_ro path sql =
  let db = Sqlite3.db_open ~mode:`READONLY path in
  let value = ref None in
  Fun.protect
    ~finally:(fun () -> ignore (Sqlite3.db_close db : bool))
    (fun () ->
       let rc =
         Sqlite3.exec
           db
           ~cb:(fun row _ ->
             match row.(0) with
             | Some text when Option.is_none !value -> value := Some (int_of_string text)
             | Some _ | None -> ())
           sql
       in
       if not (Sqlite3.Rc.is_success rc)
       then Alcotest.failf "%s failed: %s" sql (Sqlite3.Rc.to_string rc);
       !value)

let test_persistent_db_private_mode_and_incremental_auto_vacuum () =
  let dir = Filename.temp_dir "keeper-memory-search-priv-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) @@ fun () ->
  let make_fact claim =
    Masc.Keeper_memory_os_types.observed ~claim ~category:Masc.Keeper_memory_os_types.Fact ~now:1.0
      ~origin:{ kind = Masc.Keeper_memory_os_types.Authored; trace_id = "" }
  in
  let keeper_id = "priv-index" in
  let large_facts =
    List.init 40 (fun i ->
      make_fact (Printf.sprintf "fact-%02d %s" i (String.make 512 'x')))
  in
  (match Index.rank_persistent_for_facts ~keepers_dir:dir ~keeper_id ~query:"fact-00" large_facts with
   | Ok hits -> Alcotest.(check (list int)) "initial rebuild finds target" [ 0 ] (List.map fst hits)
   | Error error -> Alcotest.fail (Index.error_to_string error));
  let path = Index.db_path ~keepers_dir:dir ~keeper_id in
  Alcotest.(check int)
    "persistent index created with mode 0600"
    0o600
    ((Unix.stat path).Unix.st_perm land 0o777);
  Alcotest.(check (option int))
    "persistent index enables auto_vacuum=INCREMENTAL (2)"
    (Some 2)
    (first_int_ro path "PRAGMA auto_vacuum");
  let small_facts = [ make_fact "compact replacement entry" ] in
  (match Index.rank_persistent_for_facts ~keepers_dir:dir ~keeper_id ~query:"replacement" small_facts with
   | Ok hits -> Alcotest.(check (list int)) "rebuild after shrink finds new fact" [ 0 ] (List.map fst hits)
   | Error error -> Alcotest.fail (Index.error_to_string error));
  Alcotest.(check (option int))
    "incremental_vacuum reclaims freed pages after FTS rebuild"
    (Some 0)
    (first_int_ro path "PRAGMA freelist_count")

let () =
  Alcotest.run "Keeper memory search index"
    ["multi-query", [Alcotest.test_case "one transient index answers each query" `Quick
      test_many_queries_share_one_snapshot;
      Alcotest.test_case "later matches follow selections without reranking" `Quick
        test_unshown_matches_across_selections;
      Alcotest.test_case "a lasting match needs no separate eligibility read" `Quick
        test_no_redundant_eligibility_lookup;
      Alcotest.test_case "owner filter precedes limit and reports build cost" `Quick
      test_owner_filter_and_index_cost;
      Alcotest.test_case "short words agree with native BM25 on the same evidence" `Quick
        test_short_term_bm25;
      Alcotest.test_case "one table serves several rankings" `Quick
      test_one_table_serves_several_rankings;
      Alcotest.test_case "short (<3-char) and mixed queries match under owner filter and pooled close" `Quick
      test_short_queries_and_pooled_close;
      Alcotest.test_case "short-term rows are shared by later queries" `Quick
      test_short_term_rows_are_shared_by_later_queries;
      Alcotest.test_case "short terms looked up together rank the same" `Quick
      test_short_terms_looked_up_together_rank_the_same;
      Alcotest.test_case "the transient and persistent indexes judge short terms alike" `Quick
        test_transient_ranks_like_the_persistent_index;
      Alcotest.test_case "persistent index uses mode 0600 and incremental auto_vacuum" `Quick
      test_persistent_db_private_mode_and_incremental_auto_vacuum];
     "domain pool", [Alcotest.test_case "pooled and inline rankings agree" `Quick
      test_pool_and_inline_rank_the_same;
      Alcotest.test_case "row projection runs on the SQLite worker" `Quick
      test_row_projection_runs_with_sqlite_on_the_worker;
      Alcotest.test_case "the calling domain keeps running" `Quick
      test_the_calling_domain_keeps_running]]
