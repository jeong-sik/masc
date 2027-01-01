module Ledger = Masc.Workspace_memory_ledger
module Request = Masc.Workspace_memory_request
module Decision = Masc.Workspace_memory_decision
module Search = Masc.Workspace_memory_search_plan

let sha claim = Agent_core_sha256.hex claim
let pending keeper claim : Ledger.pending_fact =
  { fact = Ledger.Ordinary { keeper_id = keeper; claim_sha256 = sha claim }; claim }
let sourced keeper path claim : Ledger.pending_fact =
  { fact = Ledger.Source_bound { keeper_id = keeper; path; claim_sha256 = sha claim }; claim }
let render json = Ok ("Curate changed facts:\n" ^ Yojson.Safe.to_string json)
let json = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal
let member = Yojson.Safe.Util.member
let to_list = Yojson.Safe.Util.to_list

let get = function
  | Ok (Some batch) -> batch
  | Ok None -> Alcotest.fail "expected a request"
  | Error error -> Alcotest.fail (Request.error_to_string error)

let ledger_of json = match Ledger.of_json json with
  | Ok ledger -> ledger
  | Error detail -> Alcotest.fail detail

let fact_fields (fact : Ledger.pending_fact) =
  match fact.fact with
  | Ledger.Ordinary { keeper_id; claim_sha256 } ->
    ["keeper_id", `String keeper_id; "store", `String "ordinary"; "claim_sha256", `String claim_sha256]
  | Ledger.Source_bound { keeper_id; path; claim_sha256 } ->
    ["keeper_id", `String keeper_id; "store", `String "source_bound";
     "path", `String path; "claim_sha256", `String claim_sha256]
let ledger_member fact kind id_field id =
  `Assoc (fact_fields fact @ ["disposition", `Assoc ["kind", `String kind; id_field, `String id]])

(* Two Keepers' new facts share one neighbor that is already a member of a
   shared claim, and one neighbor sits in a conflict. *)
let changed = pending "writer" "Release evidence is ready"
let second = sourced "auditor" "notes/release.md" "Release evidence is ready"
let shared = sourced "reviewer" "notes/left.md" changed.claim
let disputed = pending "archivist" changed.claim
let unrelated = pending "planner" "Old meeting notes"
let third = pending "treasurer" "Quarterly budget draft is open"
let ledger = ledger_of (`Assoc [
  "schema", `String "workspace.memory.ledger.v1";
  "claims", `List [`Assoc ["claim_id", `String "c-release"; "claim", `String "The release evidence is ready"];
                   `Assoc ["claim_id", `String "c-unrelated"; "claim", `String unrelated.claim]];
  "conflicts", `List [`Assoc ["conflict_id", `String "x-release";
                              "description", `String "Conflicting release evidence"]];
  "facts", `List [ledger_member shared "claim" "claim_id" "c-release";
                  ledger_member disputed "conflict" "conflict_id" "x-release";
                  ledger_member unrelated "claim" "claim_id" "c-unrelated"]])
let current = [changed; second; shared; disputed; unrelated; third]

let lookup id depth terms =
  `Assoc [ "fact_id", `String id; "per_query", `Int depth;
           "alternative_lines", `String (String.concat "\n" terms) ]

let decode selected entries = Search.decode ~selected (`Assoc [ "searches", `List entries ])

let refused selected entries expected =
  let _, read = Search.contract ~selected in
  let answer = `Assoc ["searches", `List entries] in
  match read answer with
  | Error why -> why = expected && Result.is_error (Search.decode ~selected answer)
  | Ok _ -> false

let searches selected entries =
  match decode selected entries with
  | Ok plan -> Request.Planned plan
  | Error reason -> Alcotest.fail reason

let originals depth pending =
  let selected = List.mapi (fun i item -> string_of_int i, item) pending in
  searches selected (List.map (fun (id, _) -> lookup id depth []) selected)

(* The planner sees the same text twice. Neither its prompt digest nor a
   per-row lookup can prove which Keeper should receive which expansion. *)
let test_search_proof_after_retention () =
  let open Alcotest in
  let a = pending "north" "Open at noon" and b = pending "south" "Open at noon" in
  let ids = ["f1", a; "f2", b] in
  let prompt = Yojson.Safe.to_string (Search.input ids) in
  let selected = List.map snd ids in
  let digest = Agent_core.Checkpoint_objects.digest_of_bytes in
  let stamp = 7, digest "writer image" in
  let image _ = Some stamp in
  let plan = match decode ids [lookup "f2" 2 ["clock"]; lookup "f1" 1 ["midday"]] with
    | Ok p -> p | Error why -> fail why in
  let saved = match Search.retain ~image ~prompt ~selected plan with
    | Some value -> value | None -> fail "expected a validated search" in
  let reuse ?(read = image) ?(question = prompt) subjects =
    Search.revalidate ~image:read ~prompt:question ~selected:subjects saved
  in
  (match reuse selected with
   | Some restored ->
     check bool "each source recovers its own expansion and depth"
       true (Ledger.Fact_map.equal ( = ) plan restored)
   | None -> fail "the complete question is unchanged");
  let reject label request = check bool label true (Option.is_none request) in
  reject "identical statements from switched owners" (reuse [b; a]);
  reject "the other subject is missing" (reuse [a]);
  reject "different rendered instructions" (reuse ~question:("new instructions\n" ^ prompt) selected);
  let replace mark fact = if Ledger.compare_fact_ref fact b.fact = 0 then mark else image fact in
  reject "one writer can no longer vouch for its source" (reuse ~read:(replace None) selected);
  reject "later revision with the same digest"
    (reuse ~read:(replace (Some (8, snd stamp))) selected);
  reject "same revision with a different digest"
    (reuse ~read:(replace (Some (fst stamp, digest "other image"))) selected)
;;

(* At depth three the two exact peers leave one place for the fact
   sharing only "is". It is context and has no claim membership. *)
let prepare pending =
  get (Request.prepare ~previous_claims:Ledger.Fact_map.empty ~search:(originals 3 pending) ~render ~ledger ~current ~pending
         ~size:Request.Fill_frame ~frame:max_int ~measure:(fun _ -> Ok 0))

let ids_of field batch = batch.Request.input |> member field |> to_list |> List.map (member "id")
let contains ~sub text =
  let n = String.length sub and m = String.length text in
  let rec at i = i + n <= m && (String.equal (String.sub text i n) sub || at (i + 1)) in
  at 0
let local_id batch (fact : Ledger.pending_fact) =
  match List.find_opt (fun (_, (selected : Ledger.pending_fact)) -> selected = fact) (Request.selected_ids batch) with
  | Some (id, _) -> id
  | None -> Alcotest.fail "selected fact has no local id"

let test_each_fact_and_entry_is_listed_once () =
  let batch = prepare [changed; second] in
  let facts = ids_of "facts" batch in
  let peers = [shared; disputed; third] in
  List.iter (fun (row : Request.row) ->
    Alcotest.(check bool) "the full depth is available outside the subjects" true
      (row.neighbors = peers)) batch.rows;
  let shown = batch.input |> member "facts" |> to_list in
  let owners = List.map (fun (f : Ledger.pending_fact) -> Ledger.fact_keeper_id f.fact) (batch.selected @ peers) in
  Alcotest.(check (list string)) "each source appears once"
    (List.sort String.compare owners)
    (List.map (fun item -> member "keeper" item |> Yojson.Safe.Util.to_string) shown |> List.sort String.compare);
  Alcotest.(check int) "no id repeats" (List.length owners) (List.length (List.sort_uniq compare facts));
  let partial = List.find (fun item -> member "claim" item = `String third.claim) shown in
  Alcotest.check json "a partial match supplies no claim id" `Null (member "member_of" partial);
  let shared_id = batch.input |> member "facts" |> to_list |> List.filter (fun fact ->
      member "keeper" fact = `String "reviewer") |> List.map (member "id") in
  Alcotest.(check int) "the neighbor both rows share has one entry" 1 (List.length shared_id);
  List.iter (fun row ->
    Alcotest.(check bool) "each row names the shared neighbor by that one id" true
      (List.mem (List.hd shared_id) (member "neighbors" row |> to_list)))
    (batch.input |> member "new_facts" |> to_list);
  Alcotest.check (Alcotest.list json) "the referenced claim is listed once, the unrelated one never"
    [`Assoc ["id", `String "c1"; "claim", `String "The release evidence is ready"]]
    (batch.input |> member "claims" |> to_list);
  Alcotest.check (Alcotest.list json) "the conflict is listed once with its description"
    [`Assoc ["id", `String "x1"; "description", `String "Conflicting release evidence"]]
    (batch.input |> member "conflicts" |> to_list);
  let text = Yojson.Safe.to_string batch.input in
  List.iter (fun (fact : Ledger.pending_fact) ->
    match fact.fact with
    | Ledger.Ordinary { claim_sha256; _ } | Ledger.Source_bound { claim_sha256; _ } ->
      Alcotest.(check bool) "ledger hashes stay with the host" false (contains ~sub:claim_sha256 text))
    current;
  Alcotest.(check (list string)) "selected facts carry short ids, oldest first" ["f1"; "f2"]
    (List.map fst (Request.selected_ids batch))

let test_no_change_does_not_render_or_search () =
  let render_calls = ref 0 in
  let result = Request.prepare ~previous_claims:Ledger.Fact_map.empty ~search:Request.Selected_only
      ~render:(fun json -> incr render_calls; render json)
      ~ledger:Ledger.empty ~current:[pending "writer" "a fact"] ~pending:[]
      ~size:Request.Fill_frame ~frame:max_int ~measure:(fun _ -> Ok 0) in
  (match result with Ok None -> () | Ok (Some _) | Error _ -> Alcotest.fail "no change built a request");
  Alcotest.(check int) "render was not called" 0 !render_calls

let test_query_identity_at_the_result_limit () =
  let module Index = Masc.Keeper_memory_search_index in
  let module Limits = Masc.World_memory_search in
  let subject = pending "port" "PIER A1 야간" in
  let variant = "야간  pier\ta1" and repeated = "pier A1 야간 A1" in
  let peer = pending "pilot" "Pier A1" and translation = pending "dock" "Overnight mooring" in
  let texts = [peer.claim; translation.claim; "야간"; "pier"; "a1"] in
  (match Index.rank_many ~queries:[subject.claim; variant; repeated] texts with
   | Ok [first; same; extra] ->
     Alcotest.(check bool) "the two spellings give identical ordinals and scores" true
       (first <> [] && first = same);
     Alcotest.(check bool) "repetition changes the actual scores" true (first <> extra)
   | Ok _ -> Alcotest.fail "missing query scores"
   | Error err -> Alcotest.fail (Index.error_to_string err));
  let selected = ["new", subject] in
  let depth = Limits.max_limit / 2 in
  let search = searches selected
      [lookup "new" depth [variant; "mooring"; "MOORING"]] in
  let batch = get (Request.prepare ~search ~render ~ledger:Ledger.empty
      ~current:[subject; peer; translation] ~pending:[subject] ~previous_claims:Ledger.Fact_map.empty
      ~size:Request.Fill_frame ~frame:max_int ~measure:(fun _ -> Ok 0)) in
  Alcotest.(check int) "one original and one translation" 2 batch.index_stats.queries_executed;
  (match batch.rows with
   | [row] ->
     Alcotest.(check bool) "the translation still reaches the classifier" true
       (row.neighbors = [peer; translation])
   | _ -> Alcotest.fail "expected one selected subject");
  let refused depth expressions = refused selected [lookup "new" depth expressions] in
  Alcotest.(check bool) "different term counts still need separate results" true
    (refused depth [repeated; "mooring"] Search.Result_limit);
  Alcotest.(check bool) "a repeated long phrase is not folded either" true
    (refused Limits.max_limit [subject.claim ^ " PIER"] Search.Result_limit);
  Alcotest.(check bool) "duplicate input still consumes the word allowance" true
    (refused 1 (List.init Limits.max_words (fun _ -> "pier pier"))
       Search.Alternative_words);
  Alcotest.(check bool) "the schema enforces the maximum array length first" true
    (refused 1 (List.init (Limits.max_words + 1) (fun _ -> "pier")) Search.Wrong_shape)

let test_curator_query_spaces () =
  let module Limits = Masc.World_memory_search in
  let subject = pending "port" "야간\u{3000}부두" in
  let peer = pending "pilot" "부두 폐쇄" and translation = pending "dock" "Berthing permitted" in
  let selected = ["new", subject] in
  let run search =
    let batch = get (Request.prepare ~search ~render ~ledger:Ledger.empty
        ~current:[subject; peer; translation] ~pending:[subject] ~previous_claims:Ledger.Fact_map.empty
        ~size:Request.Fill_frame ~frame:max_int ~measure:(fun _ -> Ok 0)) in
    let item = member "facts" batch.input |> to_list |> List.find (fun row ->
        member "id" row = `String (local_id batch subject)) in
    Alcotest.check json "the classifier still sees the exact statement" (`String subject.claim)
      (member "claim" item);
    match batch.rows with
    | [row] -> batch.index_stats.queries_executed, row.neighbors
    | _ -> Alcotest.fail "expected one selected subject"
  in
  let expanded = searches selected
      [lookup "new" (Limits.max_limit / 2)
        ["야간 부두"; "야간\u{202F}부두"; "night\u{00A0}berthing"; "NIGHT berthing"]] in
  Alcotest.(check bool) "two ranked probes recover both peer facts" true
    (run expanded = (2, [peer; translation]));
  let fallback = Search.originals ~because:(Search.Walk_unavailable, []) [subject] in
  Alcotest.(check bool) "the original-only lookup recovers the same Korean peer" true
    (run (Request.Planned fallback) = (1, [peer]));
  let accepted expression = Result.is_ok (decode selected [lookup "new" 1 [expression]]) in
  let words n = String.concat "\u{3000}" (List.init n (fun _ -> "a")) in
  Alcotest.(check bool) "the last word is within the allowance" true (accepted (words Limits.max_words));
  let phrases = List.init Limits.max_words string_of_int in
  Alcotest.(check bool) "each one-word line is a separate query in the order sent" true
    (match decode selected [lookup "new" 1 phrases] with
     | Error _ -> false
     | Ok plan -> (Ledger.Fact_map.find subject.fact plan).alternatives = phrases);
  List.iter (fun text ->
    Alcotest.(check bool) "blank lines never create a partial search" true
      (refused selected [lookup "new" 1 [text]] Search.Wrong_shape))
    ["\nnight"; "night\n"; "night\n\u{3000}\nharbor"; "a\n\nb"];
  Alcotest.(check bool) "a wide separator cannot hide an extra word" true
    (refused selected [lookup "new" 1 [words (Limits.max_words + 1)]] Search.Alternative_words);
  let suffix = "\u{3000}c" in
  let bytes n = String.make (n - String.length suffix) 'b' ^ suffix in
  let pair n = lookup "new" 1 [bytes (n - String.length "항구"); "항구"] in
  Alcotest.(check bool) "the phrase separator is outside the byte allowance" true
    (Result.is_ok (decode selected [pair Limits.max_query_bytes]));
  Alcotest.(check bool) "raw UTF-8 bytes on both lines share one allowance" true
    (refused selected [pair (Limits.max_query_bytes + 1)] Search.Alternative_bytes);
  Alcotest.(check bool) "original UTF-8 bytes at the boundary fit" true (accepted (bytes Limits.max_query_bytes));
  Alcotest.(check bool) "a separator costs all its original bytes" true
    (refused selected [lookup "new" 1 [bytes (Limits.max_query_bytes + 1)]] Search.Alternative_bytes)

let test_searches_reach_sources_by_identity () =
  let dock = pending "port" "야간 계류 허용" and signal = pending "port" "등대 수리" in
  let local = pending "port" "overnight berthing" in
  let left = sourced "pilot" "west.md" "Overnight berthing permitted" in
  let right = sourced "pilot" "east.md" left.claim in
  let literal = pending "pilot" "야간 운항 현황" in
  let light = pending "pilot" "Beacon maintenance" in
  let inventory = [dock; signal; local; literal; left; right; light] in
  let selected = ["new", dock; "other", signal] in
  Alcotest.(check bool) "an empty selection has exactly the empty plan" true
    (match decode [] [] with Ok plan -> Ledger.Fact_map.is_empty plan | Error _ -> false);
  Alcotest.(check bool) "no subject can be invented for the empty selection" true
    (refused [] [lookup "new" 1 []] Search.Wrong_count);
  Alcotest.(check bool) "two labels cannot overwrite one fact's search" true
    (refused ["new", dock; "other", dock]
      [lookup "new" 1 []; lookup "other" 2 ["beacon"]] Search.Repeated_subject);
  Alcotest.(check bool) "a repeated local ID cannot cover two facts" true
    (refused ["new", dock; "new", signal]
      [lookup "new" 1 []; lookup "new" 2 ["beacon"]] Search.Repeated_subject);
  let first = lookup "new" 1 ["harbor\000tide"] in
  Alcotest.(check bool) "read the row count before validating either row" true
    (refused selected [first] Search.Wrong_count);
  Alcotest.(check bool) "unlisted subjects cannot enter the plan" true
    (refused selected [first; lookup "third" 1 []] Search.Wrong_shape);
  Alcotest.(check bool) "a failed text check precedes the second row's duplicate" true
    (refused selected [first; lookup "new" 1 []] Search.Null_character);
  let run ?(pending = [dock; signal]) ?(frame = max_int) search =
    get (Request.prepare ~search ~render ~ledger:Ledger.empty ~current:inventory ~pending
           ~previous_claims:Ledger.Fact_map.empty ~size:Request.Fill_frame ~frame
           ~measure:(fun batch ->
             Ok (List.fold_left (fun total (row : Request.row) ->
               total + List.length row.neighbors) 0 batch.rows)))
  in
  let baseline = run (originals 2 [dock; signal]) in
  let neighbors batch = List.map (fun (row : Request.row) -> row.neighbors) batch.Request.rows in
  Alcotest.(check bool) "the original query misses the paraphrases" true
    (neighbors baseline = [[literal]; []]);
  let search = searches selected
      [lookup "other" 1 ["beacon"]; lookup "new" 2
         ["overnight berthing"; "berthing"; "overnight   berthing"; dock.claim]] in
  let batch = run search in
  Alcotest.(check bool) "both files, original hit and the other subject's own retrieval" true
    (neighbors batch = [[literal; left; right]; [light]]);
  Alcotest.(check int) "one index for all searches" 1 batch.index_stats.index_builds;
  Alcotest.(check int) "repeated probes do not run twice" 5 batch.index_stats.queries_executed;
  let second_half = run ~pending:[signal] search in
  Alcotest.(check bool) "renumbering a split request cannot swap its search" true
    (neighbors second_half = [[light]]);
  let reduced = run ~pending:[dock] ~frame:2 search in
  Alcotest.(check bool) "retain both search paths in the measured frame" true
    (neighbors reduced = [[literal; left]]);
  let refuse entries =
    match decode selected entries with
    | Ok _ -> Alcotest.fail "unusable search became a plan"
    | Error _ -> ()
  in
  let keep = lookup "other" 1 [] in
  let module Limits = Masc.World_memory_search in
  List.iter refuse
    [[keep]; [keep; keep]; [keep; lookup "unseen" 1 []]; [keep; lookup "new" 0 []];
     [keep; lookup "new" 1 ["   "]]; [keep; lookup "new" 1 ["a\000b"]];
     [keep; lookup "new" max_int ["hidden"]];
     [keep; lookup "new" Limits.max_limit ["also search the original"]];
     [keep; lookup "new" 1 [String.make Limits.max_query_bytes 'x'; "z"]];
     [keep; lookup "new" 1 [String.concat " " (List.init (Limits.max_words + 1) string_of_int)]];
     [keep; lookup "new" 1 (List.init (Limits.max_words + 1) string_of_int)];
     [keep; `Assoc ["fact_id", `String "new"; "per_query", `Int 1;
                    "alternative_lines", `String ""; "keeper", `String "pilot"]]];
  let reference = run ~pending:[dock]
    (Request.Planned (Search.originals ~because:(Search.Walk_unavailable, []) [dock])) in
  let frame = String.length reference.rendered_prompt in
  let ask render_search =
    get (Request.next ~plans:Ledger.Fact_map.empty ~render_search ~render
         ~ledger:Ledger.empty ~current:inventory ~pending:[dock] ~window_tokens:(Some frame)
         ~previous_claims:Ledger.Fact_map.empty ~size:Request.Fill_frame)
  in
  let batch, step = ask (fun _ -> Error "operator template unavailable") in
  Alcotest.(check bool) "the available words still reach classification" true
    (step = Request.Classify && neighbors batch = [[literal]]);
  Alcotest.(check bool) "the operator can distinguish the template failure" true
    (match batch.rows with
     | [row] -> Search.Problems.elements row.search_problems = [Search.Template_unavailable]
     | [] | _ :: _ :: _ -> false);
  Alcotest.check json "diagnostics never change the classifier's evidence" reference.input batch.input;
  Alcotest.check json "the classifier can tell expansion was unavailable" (`Bool true)
    (member "new_facts" batch.input |> to_list |> List.hd |> member "expansion_unavailable");
  let prompt = String.make (frame + 1) 'x' in
  let batch, step = ask (fun _ -> Ok prompt) in
  Alcotest.(check bool) "only Exact can refuse the last search subject for token capacity" true
    (batch.selected = [dock] && step = Request.Plan_search prompt)

(* Both subjects outrank the old source by input order. If either uses the
   one available result to rediscover the other, the classifier cannot see
   the old claim even though all three sources have the same words. *)
let test_selected_do_not_consume_search_depth () =
  let run ~ledger ~for_second first second third =
    let pending = [first; second] in
    let plans = match decode ["a", first; "b", second] [lookup "a" 1 []; lookup "b" 1 []] with
      | Ok plans -> plans
      | Error reason -> Alcotest.fail reason
    in
    let classify size window_tokens =
      let batch, step = get (Request.next ~plans ~render_search:render ~render ~ledger
          ~current:[first; second; third] ~pending ~size ~window_tokens
          ~previous_claims:Ledger.Fact_map.empty) in
      Alcotest.(check bool) "reuses the plan across cuts" true (step = Request.Classify);
      batch
    in
    let both = classify Request.Fill_frame None in
    let neighbors batch = List.map (fun (row : Request.row) -> row.neighbors) batch.Request.rows in
    Alcotest.(check bool) "same wording at a different source remains eligible" true
      (neighbors both = [[third]; for_second]);
    Alcotest.(check int) "one additional source for the classifier" 1 (Request.other_sources both);
    let smaller = classify (Request.Up_to 1) None in
    Alcotest.(check bool) "the other subject becomes a peer after a lane split" true
      (smaller.selected = [first] && neighbors smaller = [[second]]);
    let cut = classify (Request.Up_to 2) (Some (String.length smaller.rendered_prompt)) in
    Alcotest.(check bool) "a frame split restores the excluded peer" true
      (cut.selected = [first] && neighbors cut = [[second]]);
    Alcotest.(check int) "the changed prefix reuses the table" 1 cut.index_stats.index_builds;
    both
  in
  let batch = run ~ledger ~for_second:[shared] changed second shared in
  let target = match Request.claim_ids batch with
    | [local, "c-release"] -> local
    | _ -> Alcotest.fail "the claim supported by the third source was not shown"
  in
  let join (id, _) =
    `Assoc ["fact_id", `String id; "kind", `String "join_claim"; "value", `String target]
  in
  let reply = `Assoc ["decisions", `List (List.map join (Request.selected_ids batch))] in
  let plan = match Decision.decode ~batch reply with
    | Ok plan -> plan
    | Error reason -> Alcotest.fail reason
  in
  (match Ledger.apply_plan ledger plan with
   | Error error -> Alcotest.fail (Ledger.apply_error_to_string error)
   | Ok after ->
     Alcotest.(check bool) "both join the existing group" true
       (List.for_all (fun (f : Ledger.pending_fact) ->
          Ledger.disposition after f.fact = Ledger.disposition ledger shared.fact) [changed; second]));
  let first = pending "scribe" "계류" in
  ignore (run ~ledger:Ledger.empty ~for_second:[] first (sourced "pilot" "east.md" first.claim)
            (sourced "pilot" "west.md" first.claim))

let query (source : Ledger.pending_fact) = Ledger.fact_keeper_id source.fact, source.claim

let observations =
  [ "berth", "계류 허용", "야간 계류 허용",
      "항구의 계류 시설을 점검한 다음 도심 통행 허용 시간을 별도로 검토합니다"
  ; "repair", "DB 복구", "DB 복구 완료",
      "DB 서버 용량을 점검하고 프린터 복구는 다음 주에 다시 시도합니다"
  ; "twice", "계류", "계류장 점검, 계류장 보수", "계류장 점검, 주차장 보수"
  ; "connect", "접속", "본사 접속, 지사 접속", "본사 접속, 지사 점검"
  ; "ferry", "결항 사유", "결항 사유는 강한 동풍과 높은 파도입니다", "결항 사유"
  ; "hours", "출입 시간", "부두의 출입 시간은 아침 7시부터 오후 5시까지입니다", "출입 시간"
  ; "cause", "CI 실패", "어제 CI 실패 원인은 저장 공간 부족으로 확인했습니다", "CI 실패 현황"
  ; "recover", "복구 절차", "복구 절차는 배포를 중지하고 직전 버전으로 돌아가는 것입니다", "복구 절차 목록"
  ]

(* Reuse the 8 requested sources declared in the first trial. Reverse
   the whole input to test order sensitivity. Every target and distractor
   is identified by its ledger key, not by words in its contents. *)
let wider_choice inventory single =
  let module I = Masc.Keeper_memory_search_index in
  let module Limits = Masc.World_memory_search in
  let subjects = List.map (fun (_, q, _, _) -> pending "requester" q) observations in
  let targets = List.map (fun (name, _, good, _) -> pending ("source-" ^ name) good) observations in
  let rivals = List.map (fun (name, _, _, other) -> pending ("peer-" ^ name) other) observations in
  let cases = List.combine observations targets in
  let base = subjects @ targets @ rivals in
  let exercise condition order current =
    let texts = List.map query current and queries = List.map query subjects in
    let n = List.length current in
    let revised = match I.rank_many_excluding_owners ~queries ~texts ~max_results:n with
      | Ok (rows, _) -> rows
      | Error err -> Alcotest.fail (I.error_to_string err) in
    let sources = Array.of_list current in
    let decode hits = List.map (fun (i, _) -> sources.(i)) hits in
    let indexed = List.map decode revised in
    let check_page depth =
      let batch = get (Request.prepare ~search:(originals depth subjects)
        ~size:(Request.Up_to (List.length subjects)) ~current ~ledger:Ledger.empty ~pending:subjects
        ~previous_claims:Ledger.Fact_map.empty ~render ~frame:max_int
        ~measure:(fun b -> Ok (String.length b.rendered_prompt))) in
      if batch.selected <> subjects then Alcotest.fail "changed subject identities";
      let raw = batch.input |> member "facts" |> to_list in
      let by_id = Hashtbl.create (List.length raw) in
      List.iter (fun fact ->
        let text name = Yojson.Safe.Util.to_string (member name fact) in
        Hashtbl.add by_id (text "id") (text "keeper", text "claim")) raw;
      let read id = Hashtbl.find by_id (Yojson.Safe.Util.to_string id) in
      List.iter2 (fun (r : Request.row) record ->
        if read (member "id" record) <> query r.fact
           || List.map read (member "neighbors" record |> to_list) <> List.map query r.neighbors
        then Alcotest.fail "serialized model input changed identity or order")
        batch.rows (member "new_facts" batch.input |> to_list);
      List.iter2 (fun full (row : Request.row) ->
        if row.neighbors <> List.take depth full || row.omitted_neighbors <> 0 then
          Alcotest.fail "different candidates or frame cut";
        match row.search_depth with
        | Some d when d.per_query = depth && d.has_more = (List.length full > depth) -> ()
        | None | Some _ -> Alcotest.fail "depth differs from actual eligible pool")
        indexed batch.rows
    in
    List.iter check_page [1; Limits.default_limit; Limits.max_limit];
    List.iter2 (fun ((name, _, _, _), (wanted : Ledger.pending_fact)) after ->
      let rank = match List.find_index (fun (r : Ledger.pending_fact) ->
          Ledger.compare_fact_ref wanted.fact r.fact = 0) (decode after) with
        | None -> 0
        | Some i -> i + 1 in
      Printf.eprintf "REPEAT_TRIAL,%s,%d,%s,%s,%d,%d,%d,%d\n%!"
        condition n order name (List.length after) rank Limits.default_limit Limits.max_limit)
      cases revised
  in
  let expanded rows = base @ List.take (4000 - List.length base) rows in
  List.iter (fun (condition, current) ->
      exercise condition "forward" current; exercise condition "reversed" (List.rev current))
    ["WIDER", base; "WIDER", expanded inventory; "ONCE", expanded single]
;;

let depth_control () =
  let topic = [|"계류 허용"; "DB 복구"; "계류"; "접속"; "결항 사유"; "출입 시간"; "CI 실패"; "복구 절차"|] in
  let writer i = Printf.sprintf "keeper%d" (i mod 25) in
  let mask words =
    let bytes = String.length words and out = Buffer.create (String.length words) in
    let rec copy i =
      if i < bytes then (
        let cp = String.get_utf_8_uchar words i in
        Buffer.add_char out (if words.[i] = ' ' then ' ' else 'z');
        copy (i + Uchar.utf_decode_length cp))
    in
    copy 0;
    Buffer.contents out
  in
  let build replacement = List.init 4000 (fun i ->
      let words = topic.(i mod Array.length topic) in
      let extra = if i mod 3 = 0 then replacement words else "관련 내역과 기한을 보고합니다." in
      pending (writer i) (Printf.sprintf "F%04d %02d %s %s" i (i mod 97) words extra)) in
  let inventory = build Fun.id in
  wider_choice inventory (build mask)
;;

(* The planner asks for just one source. A frequent short word used to
   outrank even the exact equipment identifier in this six-row corpus. *)
let test_a_common_word_does_not_take_the_one_neighbor () =
  let subject = pending "writer" "DB ZX9012" in
  let distinctive = sourced "pilot" "records/engine.md" "ZX9012" in
  let frequent = List.init 4 (fun i ->
      pending "archivist" (Printf.sprintf "DB %04d" i)) in
  let pending = [subject] in
  let current = subject :: (frequent @ [distinctive]) in
  let batch = get (Request.prepare ~search:(originals 1 pending) ~render
      ~ledger:Ledger.empty ~current ~pending ~previous_claims:Ledger.Fact_map.empty
      ~size:Request.Fill_frame ~frame:max_int ~measure:(fun _ -> Ok 0)) in
  Alcotest.(check bool) "the classifier gets the identifier's source at depth one" true
    (List.map (fun (row : Request.row) -> row.neighbors) batch.rows = [[distinctive]]);
  Alcotest.(check int) "no extra lookup is needed" 1 batch.index_stats.queries_executed;
  Alcotest.(check int) "a search hit cannot manufacture an existing group" 0
    (List.length (Request.claim_ids batch))

let test_inflected_neighbors () =
  let run subject peers depth =
    let pending = [subject] in
    let batch = get (Request.prepare ~search:(originals depth pending) ~render
        ~ledger:Ledger.empty ~current:(subject :: peers) ~pending
        ~previous_claims:Ledger.Fact_map.empty ~size:Request.Fill_frame
        ~frame:max_int ~measure:(fun _ -> Ok 0)) in
    match batch.rows with
    | [row] -> row.neighbors, Option.map (fun (d : Request.search_depth) -> d.has_more) row.search_depth
    | _ -> Alcotest.fail "expected the question about the single pending fact"
  in
  let subject = pending "writer" "deploy blocked" in
  let inflected = pending "operator" "nightly deploys stalled" in
  let own = pending "writer" "deploys" in
  let interior = pending "third" "redeploy" in
  let literal = pending "auditor" "deploy requires a signed approval on the remote site" in
  Alcotest.(check bool) "the subject and its owner's other claims cannot hide a stem peer" true
    (run subject [own; interior; inflected] 1 = ([inflected], Some false));
  Alcotest.(check bool) "the plural also retrieves the singular" true
    (run inflected [subject] 1 = ([subject], Some false));
  Alcotest.(check bool) "a literal peer takes the first slot and reports the extra peer" true
    (run subject [inflected; literal] 1 = ([literal], Some true));
  Alcotest.(check bool) "a wider page retains both sources in retrieval order" true
    (run subject [literal; inflected] 2 = ([literal; inflected], Some false))

(* At depth one a tie would send the first source to the model and hide
   the other. Change input order while keeping the actual sources fixed. *)
let test_short_term_neighbors () =
  let inspect query expected other =
    let subject = pending "writer" query in
    let pending = [subject] in
    let first peers =
      let batch = get (Request.prepare ~search:(originals 1 pending) ~render
          ~ledger:Ledger.empty ~current:(subject :: peers) ~pending
          ~previous_claims:Ledger.Fact_map.empty ~size:Request.Fill_frame
          ~frame:max_int ~measure:(fun _ -> Ok 0)) in
      Alcotest.(check bool) "the intended source is the only neighbor shown" true
        (List.map (fun (row : Request.row) -> row.neighbors) batch.rows = [[expected]]);
      Alcotest.(check int) "one index lookup selects the evidence" 1 batch.index_stats.queries_executed
    in
    first [other; expected];
    first [expected; other]
  in
  inspect "계류 허용"
    (sourced "pilot" "berth.md" "야간 계류 허용")
    (pending "reporter" "항구의 계류 시설을 점검한 다음 도심 통행 허용 시간을 별도로 검토합니다");
  inspect "계류"
    (pending "pilot" "계류장 점검, 계류장 보수")
    (pending "reporter" "계류장 점검, 주차장 보수")

(* Growing the selection can hide the only extra match without changing
   any displayed neighbor. Shrinking it must make that match eligible again. *)
let test_depth_tracks_eligible_sources () =
  let subject = pending "writer" "계류" and own = pending "writer" "계류 허용" in
  let peer = pending "pilot" "계류 허용" in
  let extra = pending "dock" "계류 관련 항만 시설과 접안 일정을 함께 점검했습니다" in
  let run ?(others = [extra]) ?(frame = max_int) size =
    let pending = subject :: others in
    get (Request.prepare ~search:(originals 1 pending) ~render ~ledger:Ledger.empty
      ~current:(subject :: own :: peer :: others) ~pending ~size ~frame
      ~previous_claims:Ledger.Fact_map.empty ~measure:(fun batch -> Ok (List.length batch.rows)))
  in
  let verify label more (batch : Request.batch) =
    let row = List.hd batch.rows in
    Alcotest.(check bool) "only the best eligible peer is delivered" true (row.neighbors = [peer]);
    Alcotest.(check int) "a further hit is not a frame omission" 0 row.omitted_neighbors;
    Alcotest.(check (option (pair int bool))) label (Some (1, more))
      (Option.map (fun (d : Request.search_depth) -> d.per_query, d.has_more) row.search_depth)
  in
  let one = run (Request.Up_to 1) in
  verify "an extra eligible source" true one;
  Alcotest.(check int) "one ranking for the page and remaining hits" 1 one.index_stats.queries_executed;
  let exact = run ~others:[] (Request.Up_to 1) in
  verify "own sources cannot create an overflow" false exact;
  Alcotest.check json "lookahead has no effect on model input" exact.input one.input;
  let grown = run Request.Fill_frame in
  Alcotest.(check int) "both subjects are selected" 2 (List.length grown.rows);
  Alcotest.(check int) "the displayed peer is stable, each subject needs just one ranking"
    2 grown.index_stats.queries_executed;
  verify "the extra source became a subject" false grown;
  verify "the cut restored that source" true (run ~frame:1 (Request.Up_to 2));
  let reduced = get (Request.reduce_evidence ~render ~ledger:Ledger.empty one) in
  let row = List.hd reduced.rows in
  Alcotest.(check bool) "independent evidence survives a frame reduction" true
    (row.neighbors = [] && row.omitted_neighbors = 1 && row.search_depth = (List.hd one.rows).search_depth)

let test_model_answer_uses_request_local_ids () =
  let batch = prepare [changed; second] in
  let id_of = local_id batch in
  let row id kind value = `Assoc ["fact_id", `String id; "kind", `String kind; "value", `String value] in
  let answer rows = `Assoc ["decisions", `List rows] in
  let valid = answer [row (id_of changed) "join_claim" "c1"; row (id_of second) "join_conflict" "x1"] in
  let plan = match Decision.decode ~batch valid with
    | Ok plan -> plan | Error detail -> Alcotest.fail detail in
  let assignments = Ledger.assignments plan in
  Alcotest.(check bool) "local ids map back to ledger identities" true
    (assignments = [{ Ledger.fact = changed.fact; decision = Ledger.Join_claim "c-release" };
                    { fact = second.fact; decision = Ledger.Join_conflict "x-release" }]);
  (match Ledger.apply_plan ledger plan with
   | Ok applied -> Alcotest.(check int) "both facts are disposed" 5 (List.length (Ledger.dispositions applied))
   | Error error -> Alcotest.fail (Ledger.apply_error_to_string error));
  let refused label raw = match Decision.decode ~batch raw with
    | Ok _ -> Alcotest.fail (label ^ " was accepted")
    | Error _ -> () in
  refused "a ledger claim id instead of the shown id"
    (answer [row (id_of changed) "join_claim" "c-release"; row (id_of second) "exclude" "out of scope"]);
  refused "a claim the request does not show"
    (answer [row (id_of changed) "join_claim" "c9"; row (id_of second) "exclude" "out of scope"]);
  refused "a neighbor instead of a selected fact"
    (answer [row "f3" "exclude" "no"; row (id_of second) "exclude" "out of scope"]);
  refused "duplicate fact" (answer [row (id_of changed) "exclude" "one"; row (id_of changed) "exclude" "two"]);
  refused "missing fact" (answer [row (id_of changed) "exclude" "one"]);
  refused "extra decision field"
    (answer [`Assoc ["fact_id", `String (id_of changed);
                     "kind", `String "exclude"; "value", `String "one"; "more", `Bool false];
             row (id_of second) "exclude" "two"]);
  refused "a wide blank cannot become a new claim"
    (answer [row (id_of changed) "create_claim" "　"; row (id_of second) "exclude" "two"]);
  refused "unknown action" (answer [row (id_of changed) "magic" "one"; row (id_of second) "exclude" "two"]);
  let left = row (id_of changed) and right = row (id_of second) in
  let creates = left "create_claim" "The release evidence is ready" in
  let conflict = left "create_conflict" "The records disagree" in
  refused "conflict with no other selected witness"
    (answer [conflict; right "exclude" "unrelated"]);
  refused "independent descriptions do not establish a pair"
    (answer [conflict; right "create_conflict" "The records disagree"]);
  refused "wrong creator kind"
    (answer [creates; right "join_new_conflict" (id_of changed)]);
  refused "the creator is only a neighbour"
    (answer [creates; right "join_new_claim" "f3"]);
  refused "a fact cannot create a group by joining itself"
    (answer [creates; right "join_new_claim" (id_of second)]);
  refused "a cycle"
    (answer [left "join_new_claim" (id_of second); right "join_new_claim" (id_of changed)]);
  refused "an existing group needs its own shown id"
    (answer [left "join_claim" "c1"; right "join_new_claim" (id_of changed)]);
  let apply rows =
    let plan = match Decision.decode ~batch (answer rows) with
      | Ok value -> value | Error detail -> Alcotest.fail detail in
    match Ledger.apply_plan ledger plan with
    | Ok value -> value | Error error -> Alcotest.fail (Ledger.apply_error_to_string error)
  in
  let separate = apply [creates; right "create_claim" "The release evidence is ready"] in
  Alcotest.(check int) "the old claim and both independent new claims keep their identities"
    4 (List.length (Ledger.claims separate));
  let paired = apply [right "join_new_claim" (id_of changed); creates] in
  Alcotest.(check int) "a direct join starts exactly one new group" 3 (List.length (Ledger.claims paired));
  Alcotest.(check bool) "a member before its creator resolves to that creator" true
    (Ledger.disposition paired changed.fact = Ledger.disposition paired second.fact);
  let disputed = apply [right "join_new_conflict" (id_of changed); conflict] in
  let conflict_id fact = match Ledger.disposition disputed fact with
    | Some (Ledger.Conflict_member id) -> id
    | Some (Ledger.Claim_member _ | Excluded _) | None -> Alcotest.fail "conflict member missing" in
  Alcotest.(check string) "two selected sources share the new conflict"
    (conflict_id changed.fact) (conflict_id second.fact);
  Alcotest.(check int) "the existing single-source group remains readable"
    2 (List.length (Ledger.conflicts disputed))

(* A fact an answer revised from an earlier fact names the claims that
   earlier fact supported (RFC shared-ledger-keeps-support-through-molt-and-revise
   §3.2). The request lists them in its claim table even when no neighbor
   belongs to them, names them on the fact's row, and accepts a join to one. *)
let test_a_revised_fact_names_its_previous_claims () =
  let previous_claims = Ledger.Fact_map.singleton changed.fact [ "c-unrelated" ] in
  let batch =
    get (Request.prepare ~previous_claims ~search:(originals 3 [changed; second]) ~render ~ledger ~current
           ~pending:[changed; second] ~size:Request.Fill_frame ~frame:max_int ~measure:(fun _ -> Ok 0)) in
  let local_claim =
    match List.find_opt (fun (_, claim_id) -> String.equal claim_id "c-unrelated") (Request.claim_ids batch) with
    | Some (local, _) -> local
    | None -> Alcotest.fail "the previous claim is not in the claim table"
  in
  let row_of fact =
    match List.find_opt (fun row -> member "id" row = `String (local_id batch fact))
            (member "new_facts" batch.input |> to_list) with
    | Some row -> row
    | None -> Alcotest.fail "a selected fact has no row"
  in
  Alcotest.check json "the revised fact names its previous claim" (`List [ `String local_claim ])
    (member "previous_claims" (row_of changed));
  Alcotest.check json "another fact names none" (`List []) (member "previous_claims" (row_of second));
  let plans = Ledger.Fact_map.union (fun _ _ _ -> Alcotest.fail "expected distinct subjects")
      (Search.originals ~because:(Search.Walk_stopped, []) [changed])
      (Search.originals ~because:(Search.Http_429, []) [second]) in
  let smallest, step = get (Request.next ~plans
      ~render_search:render ~render ~ledger ~current ~pending:[changed; second]
      ~window_tokens:(Some (String.length changed.claim)) ~previous_claims ~size:(Request.Up_to 2)) in
  Alcotest.(check bool) "ranked context can shrink without dropping the revised source or its support" true
    (step = Request.Classify && smallest.selected = [changed]
     && match smallest.rows with
        | [row] -> row.neighbors = [] && row.omitted_neighbors > 0
                   && Search.Problems.elements row.search_problems = [Search.Walk_stopped]
                   && row.previous_claims = ["c-unrelated"]
        | [] | _ :: _ :: _ -> false);
  Alcotest.(check (list string)) "the minimum keeps the accepted previous claim reference"
    ["c-unrelated"] (List.map snd (Request.claim_ids smallest));
  (* The neighboring member takes the first claim id. After it drops
     out of the prompt that same local id must name the previous claim. *)
  let full = get (Request.prepare ~previous_claims ~search:(originals 1 [changed])
      ~render ~ledger ~current:[changed; shared] ~pending:[changed]
      ~size:Request.Fill_frame ~frame:max_int ~measure:(fun _ -> Ok 0)) in
  let reduced = get (Request.reduce_evidence ~render ~ledger full) in
  let previous (request : Request.batch) =
    match member "new_facts" request.input |> to_list with
    | [row] -> member "previous_claims" row |> to_list |> List.hd
    | _ -> Alcotest.fail "expected one subject"
  in
  let joined value =
    let decision = `Assoc ["fact_id", `String (local_id reduced changed);
                           "kind", `String "join_claim"; "value", value] in
    Decision.decode ~batch:reduced (`Assoc ["decisions", `List [decision]]) in
  Alcotest.(check bool) "a removed claim id cannot enter the reduced decision" true
    (Result.is_error (joined (previous full)));
  Alcotest.(check bool) "the remapped previous claim resolves to the right ledger record" true
    (match joined (previous reduced) with
     | Ok plan ->
       Ledger.assignments plan = [{ Ledger.fact = changed.fact; decision = Ledger.Join_claim "c-unrelated" }]
     | Error _ -> false);
  Alcotest.(check bool) "no more context to remove and no additional ranking" true
    (Request.reduce_evidence ~render ~ledger reduced = Ok None && reduced.index_stats = full.index_stats);
  let answer = `Assoc ["decisions", `List
    [ `Assoc ["fact_id", `String (local_id batch changed); "kind", `String "join_claim"; "value", `String local_claim]
    ; `Assoc ["fact_id", `String (local_id batch second); "kind", `String "exclude"; "value", `String "out of scope"] ]] in
  (match Decision.decode ~batch answer with
   | Ok plan ->
     Alcotest.(check bool) "a join to the previous claim maps back to its ledger id" true
       (List.mem { Ledger.fact = changed.fact; decision = Ledger.Join_claim "c-unrelated" } (Ledger.assignments plan))
   | Error detail -> Alcotest.fail detail)

(* Here the eligible peers stay fixed across every size probe, so each
   subject needs exactly one lookup. Above we exercise changing peers. *)
let backlog () =
  let facts = List.init 40 (fun i -> pending "writer" ("Changed claim number " ^ string_of_int i)) in
  facts, pending "peer" "Changed claim" :: facts

let test_mixed_backlog_recovers_peers_after_bisection () =
  let facts = List.init 40 (fun i -> pending ("keeper-" ^ string_of_int i)
      ("Changed claim number " ^ string_of_int i)) in
  let search = originals 1 facts in
  let within size frame =
    let probes = ref 0 in
    let measure (batch : Request.batch) =
      let count = List.length batch.selected in
      probes := !probes + count;
      Ok count
    in
    let batch = get (Request.prepare ~previous_claims:Ledger.Fact_map.empty ~search ~render
           ~ledger:Ledger.empty ~current:facts ~pending:facts ~size ~frame
           ~measure) in
    Alcotest.(check bool) "at most one original lookup per subject per measured prefix" true
      (batch.index_stats.queries_executed <= !probes);
    batch
  in
  (* Growing past five and cutting back must find the same evidence as a
     direct five-subject request, including queries with short numbers. *)
  let chosen = List.take 5 facts in
  let expected = within (Request.Up_to (List.length chosen)) max_int in
  let peers batch = List.map (fun (row : Request.row) -> row.neighbors) batch.Request.rows in
  List.iter (fun size ->
    let batch = within size (List.length chosen) in
    Alcotest.(check bool) "the oldest subjects survive the cut" true (batch.selected = chosen);
    Alcotest.(check bool) "the same outside evidence survives the cut" true
      (peers batch = peers expected &&
       List.for_all (function [peer] -> not (List.mem peer chosen) | _ -> false) (peers batch));
    Alcotest.(check int) "one table across all probes" 1 batch.index_stats.index_builds)
    [Request.Fill_frame; Request.Up_to 6]

let test_first_batch_fills_the_frame_with_the_oldest_facts () =
  let facts, current = backlog () in
  (* Stands in for the host's measure (the submit it would send) with a fixed
     size per selected fact, so the frame is a number of facts. *)
  let per_fact = 100 in
  let within ?(measure = fun (batch : Request.batch) -> Ok (per_fact * List.length batch.rows)) frame =
    Request.prepare ~previous_claims:Ledger.Fact_map.empty ~search:(originals 1 facts) ~render ~ledger:Ledger.empty ~current ~pending:facts
      ~size:Request.Fill_frame ~frame ~measure in
  let batch = get (within ((5 * per_fact) + (per_fact / 2))) in
  Alcotest.(check bool) "the five oldest facts fill a five-fact frame" true (batch.selected = List.take 5 facts);
  Alcotest.(check bool) "ranking stops at the first size that does not fit" true
    (batch.index_stats.queries_executed <= 2 * List.length batch.selected);
  Alcotest.(check int) "one index table serves the whole preparation" 1 batch.index_stats.index_builds;
  Alcotest.(check int) "a frame that holds every fact takes them all" 40
    (List.length (get (within (40 * per_fact))).selected);
  (match within (per_fact - 1) with
   | Error (Request.Exceeds_frame { minimum; bytes; frame }) ->
     Alcotest.(check bool) "the refusal keeps the oldest fact" true (minimum.selected = List.take 1 facts);
     Alcotest.(check (pair int int)) "with its measured size and the frame" (per_fact, per_fact - 1) (bytes, frame)
   | Ok _ | Error (Request.Render_failed _ | Index_unavailable _ | Invalid_batch _
                  | Measure_failed _ | Invalid_size _) ->
     Alcotest.fail "a fact larger than the frame was not refused");
  (match within ~measure:(fun _ -> Error "no request") max_int with
   | Error (Request.Measure_failed _) -> ()
   | Ok _ | Error (Request.Render_failed _ | Index_unavailable _ | Invalid_batch _
                  | Exceeds_frame _ | Invalid_size _) ->
     Alcotest.fail "a failed measure was not reported")

let test_next_batch_takes_at_most_the_answered_size () =
  let facts, current = backlog () in
  let per_fact = 100 in
  let measure (batch : Request.batch) = Ok (per_fact * List.length batch.rows) in
  let within size frame =
    Request.prepare ~previous_claims:Ledger.Fact_map.empty ~search:(originals 1 facts) ~render ~ledger:Ledger.empty ~current ~pending:facts
      ~size ~frame ~measure in
  let every_fact = 40 * per_fact in
  let batch = get (within (Request.Up_to 3) every_fact) in
  Alcotest.(check bool) "an answered size of three takes the three oldest facts" true
    (batch.selected = List.take 3 facts);
  Alcotest.(check int) "and ranks only those three" 3 batch.index_stats.queries_executed;
  (* Six is not a power of two, so filling the frame by doubling would rank
     eight facts here. *)
  let batch = get (within (Request.Up_to 6) (5 * per_fact)) in
  Alcotest.(check bool) "a frame below the answered size still bounds the batch" true
    (batch.selected = List.take 5 facts);
  Alcotest.(check bool) "without ranking past the answered size" true
    (batch.index_stats.queries_executed <= 6);
  Alcotest.(check int) "an answered size above the backlog takes the backlog" 40
    (List.length (get (within (Request.Up_to 100) every_fact)).selected);
  (match within (Request.Up_to 4) (per_fact - 1) with
   | Error (Request.Exceeds_frame { minimum; _ }) ->
     Alcotest.(check bool) "the frame still refuses an oldest fact it cannot hold" true
       (minimum.selected = List.take 1 facts)
   | Ok _ | Error (Request.Render_failed _ | Index_unavailable _ | Invalid_batch _
                  | Measure_failed _ | Invalid_size _) ->
     Alcotest.fail "an answered size bypassed the frame");
  (match within (Request.Up_to 0) every_fact with
   | Error (Request.Invalid_size 0) -> ()
   | Ok _ | Error (Request.Render_failed _ | Index_unavailable _ | Invalid_batch _
                  | Measure_failed _ | Exceeds_frame _ | Invalid_size _) ->
     Alcotest.fail "an empty batch size was accepted")

let test_single_fact_with_oversized_neighbors_trims_neighbor_prefix () =
  let facts = List.init 6 (fun i ->
      pending ("keeper-" ^ string_of_int i)
        ("Shared memory claim keyword number " ^ string_of_int i)) in
  let measure (batch : Request.batch) =
    match batch.rows with
    | [ row ] -> Ok (100 + (80 * List.length row.neighbors))
    | rows -> Ok (1000 * List.length rows)
  in
  let prepare frame =
    Request.prepare ~previous_claims:Ledger.Fact_map.empty ~search:(originals 5 facts) ~render
      ~ledger:Ledger.empty ~current:facts ~pending:facts
      ~size:Request.Fill_frame ~frame ~measure
  in
  let batch = get (prepare 260) in
  (match batch.rows with
   | [ row ] ->
     Alcotest.(check bool) "keeps the oldest pending fact" true (row.fact = List.hd facts);
     Alcotest.(check int) "trims ranked neighbors to fit the frame" 2 (List.length row.neighbors);
     Alcotest.check json "classifier sees that retrieved evidence did not fit" (`Int 3)
       (member "new_facts" batch.input |> to_list |> List.hd |> member "omitted_neighbors")
   | _ -> Alcotest.fail "expected a single-row trimmed batch");
  (match prepare 90 with
   | Error (Request.Exceeds_frame { minimum; bytes; frame }) ->
     Alcotest.(check bool) "names the oldest fact when zero neighbors still overflow" true
       (minimum.selected = List.take 1 facts);
     Alcotest.(check int) "the minimum did not lose the lookup receipt" 1 minimum.index_stats.index_builds;
     Alcotest.(check int) "the minimum has no optional context" 0 (Request.other_sources minimum);
     Alcotest.check json "all retrieved sources are reported as omitted" (`Int 5)
       (member "new_facts" minimum.input |> to_list |> List.hd |> member "omitted_neighbors");
     Alcotest.(check int) "reports the requested frame" 90 frame;
     Alcotest.(check int) "reports measured zero-neighbor size" 100 bytes
   | Ok _ | Error (Request.Render_failed _ | Index_unavailable _ | Invalid_batch _
                  | Measure_failed _ | Invalid_size _) ->
     Alcotest.fail "expected Exceeds_frame when even zero neighbors exceed the frame")

let with_cpu_pool f =
  Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
    let previous = Domain_pool_ref.get () in
    Eio_guard.enable ();
    Fun.protect ~finally:(fun () ->
      (match previous with
       | Some pool -> Domain_pool_ref.set pool
       | None -> Domain_pool_ref.clear_for_tests ());
      Eio_guard.disable ()) (fun () ->
      let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
      Domain_pool_ref.set pool;
      f ~sw ~caller:(Domain.self () :> int))))

let prepare_with ~render ~measure =
  Request.prepare ~previous_claims:Ledger.Fact_map.empty ~search:(originals 3 [changed; second]) ~render ~ledger ~current ~pending:[changed; second]
    ~size:Request.Fill_frame ~frame:max_int ~measure

let test_preparation_owns_its_cpu_domain () =
  let expected = get (prepare_with ~render ~measure:(fun _ -> Ok 0)) in
  with_cpu_pool (fun ~sw:_ ~caller ->
    let rendered_on = Atomic.make [] and measured_on = Atomic.make [] in
    let record target =
      let worker = (Domain.self () :> int) in
      (* A nested submit on a one-worker pool must finish on that worker. *)
      let nested = Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () -> (Domain.self () :> int)) in
      Atomic.set target ((worker, nested) :: Atomic.get target) in
    let actual = get (prepare_with
      ~render:(fun input -> record rendered_on; render input)
      ~measure:(fun _ -> record measured_on; Ok 0)) in
    List.iter (fun seen ->
      Alcotest.(check bool) "callback was exercised" true (seen <> []);
      List.iter (fun (worker, nested) ->
        Alcotest.(check bool) "preparation runs off the caller domain" true (worker <> caller);
        Alcotest.(check int) "nested work stays on its worker" worker nested) seen)
      [Atomic.get rendered_on; Atomic.get measured_on];
    Alcotest.check json "pool placement does not change the request" expected.input actual.input;
    Alcotest.(check bool) "or the ids it maps back" true
      (Request.selected_ids expected = Request.selected_ids actual
       && Request.claim_ids expected = Request.claim_ids actual
       && Request.conflict_ids expected = Request.conflict_ids actual))

let test_preparation_does_not_replay_a_failed_callback () =
  with_cpu_pool (fun ~sw:_ ~caller:_ ->
    let entered = Atomic.make 0 in
    let original = Failure "render already performed its effect" in
    (match prepare_with ~render:(fun _ ->
       ignore (Atomic.fetch_and_add entered 1); raise original) ~measure:(fun _ -> Ok 0) with
     | Ok _ | Error _ -> Alcotest.fail "callback exception disappeared"
     | exception actual -> Alcotest.(check bool) "original exception propagates" true (actual == original));
    Alcotest.(check int) "failed callback executes once" 1 (Atomic.get entered))

let test_preparation_cancellation_joins_callback_cleanup () =
  with_cpu_pool (fun ~sw:_ ~caller:_ ->
    let entered, entered_u = Eio.Promise.create () in
    let cleaned = Atomic.make false and calls = Atomic.make 0 in
    Eio.Fiber.first
      (fun () ->
        ignore (prepare_with ~render:(fun _ ->
          ignore (Atomic.fetch_and_add calls 1);
          Eio.Switch.run (fun worker_sw ->
            Eio.Switch.on_release worker_sw (fun () -> Atomic.set cleaned true);
            Eio.Promise.resolve entered_u ();
            Eio.Fiber.await_cancel ())) ~measure:(fun _ -> Ok 0)))
      (fun () -> Eio.Promise.await entered);
    Alcotest.(check int) "cancelled callback was entered once" 1 (Atomic.get calls);
    Alcotest.(check bool) "caller returns after worker cleanup" true (Atomic.get cleaned))

let () =
  Alcotest.run "Workspace memory request"
    [ "request shape", [Alcotest.test_case "each fact and entry is listed once" `Quick
                         test_each_fact_and_entry_is_listed_once
                       ; Alcotest.test_case "replicate the repeated topics" `Quick depth_control
                       ; Alcotest.test_case "no change is silent" `Quick
                         test_no_change_does_not_render_or_search
                       ; Alcotest.test_case "alternate wording finds sources across a frame cut" `Quick
                         test_searches_reach_sources_by_identity
                       ; Alcotest.test_case "a retained plan needs every ordered subject and writer proof" `Quick
                         test_search_proof_after_retention
                       ; Alcotest.test_case "equivalent searches leave room for a translation" `Quick
                         test_query_identity_at_the_result_limit
                       ; Alcotest.test_case "Unicode spacing agrees across planning and retrieval" `Quick
                           test_curator_query_spaces
                       ; Alcotest.test_case "selected sources leave search depth to other evidence" `Quick
                         test_selected_do_not_consume_search_depth
                       ; Alcotest.test_case "one available neighbor carries the distinctive evidence" `Quick
                         test_a_common_word_does_not_take_the_one_neighbor
                       ; Alcotest.test_case "inflections reach the classifier across owner exclusions" `Quick
                         test_inflected_neighbors
                       ; Alcotest.test_case "short queries select evidence in either input order" `Quick
                           test_short_term_neighbors
                       ; Alcotest.test_case "search depth follows eligible matches across frame cuts" `Quick
                           test_depth_tracks_eligible_sources
                       ; Alcotest.test_case "a mixed backlog restores peers after bisection" `Quick
                         test_mixed_backlog_recovers_peers_after_bisection
                       ; Alcotest.test_case "model answer uses request-local ids" `Quick
                         test_model_answer_uses_request_local_ids
                       ; Alcotest.test_case "a revised fact names its previous claims" `Quick
                           test_a_revised_fact_names_its_previous_claims
                       ; Alcotest.test_case "first batch fills the frame with the oldest facts" `Quick
                         test_first_batch_fills_the_frame_with_the_oldest_facts
                       ; Alcotest.test_case "next batch takes at most the answered size" `Quick
                         test_next_batch_takes_at_most_the_answered_size
                       ; Alcotest.test_case "single fact trims ranked neighbors to fit frame" `Quick
                         test_single_fact_with_oversized_neighbors_trims_neighbor_prefix ]
    ; "CPU execution", [Alcotest.test_case "preparation owns its CPU domain" `Quick
                         test_preparation_owns_its_cpu_domain
                       ; Alcotest.test_case "callback failure is not replayed" `Quick
                         test_preparation_does_not_replay_a_failed_callback
                       ; Alcotest.test_case "cancellation joins callback cleanup" `Quick
                         test_preparation_cancellation_joins_callback_cleanup] ]
