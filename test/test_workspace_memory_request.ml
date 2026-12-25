module Ledger = Masc.Workspace_memory_ledger
module Request = Masc.Workspace_memory_request
module Decision = Masc.Workspace_memory_decision

let sha claim = Agent_core_sha256.digest_string claim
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
  let hex digest = `String (Agent_core_sha256.to_hex digest) in
  match fact.fact with
  | Ledger.Ordinary { keeper_id; claim_sha256 } ->
    ["keeper_id", `String keeper_id; "store", `String "ordinary"; "claim_sha256", hex claim_sha256]
  | Ledger.Source_bound { keeper_id; path; claim_sha256 } ->
    ["keeper_id", `String keeper_id; "store", `String "source_bound";
     "path", `String path; "claim_sha256", hex claim_sha256]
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
(* Three other Keepers hold the same claim text, so a limit of three takes
   exactly those; the unrelated fact never becomes a neighbor. *)
let prepare ?(neighbors = 3) pending =
  get (Request.prepare ~previous_claims:Ledger.Fact_map.empty ~neighbor_limit:neighbors ~render ~ledger ~current ~pending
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
  Alcotest.(check int) "two new facts and two shared neighbors, each listed once" 4 (List.length facts);
  Alcotest.(check int) "no id repeats" 4 (List.length (List.sort_uniq compare facts));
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
      Alcotest.(check bool) "ledger hashes stay in the host snapshot" false
        (contains ~sub:(Agent_core_sha256.to_hex claim_sha256) text))
    current;
  Alcotest.(check (list string)) "selected facts carry short ids, oldest first" ["f1"; "f2"]
    (List.map fst (Request.selected_ids batch))

let test_narrow_keeps_the_oldest_half_and_its_context () =
  let batch = prepare [changed; second; third] in
  let narrowed = match Request.narrow ~render ~ledger batch with
    | Ok (Some narrowed) -> narrowed
    | Ok None -> Alcotest.fail "a three-row batch was indivisible"
    | Error error -> Alcotest.fail (Request.error_to_string error) in
  Alcotest.(check bool) "the oldest row stays" true (narrowed.selected = [changed]);
  Alcotest.(check bool) "neighbors stay whole" true
    ((List.hd narrowed.rows).neighbors = (List.hd batch.rows).neighbors);
  Alcotest.(check bool) "only facts the kept row references are listed" true
    (List.length (ids_of "facts" narrowed) = 1 + List.length (List.hd narrowed.rows).neighbors);
  (match Request.narrow ~render ~ledger batch with
   | Ok (Some again) ->
     Alcotest.check json "one parent always yields the same child"
       (Request.batch_to_json narrowed) (Request.batch_to_json again);
     Alcotest.(check string) "and the same child prompt" narrowed.rendered_prompt again.rendered_prompt
   | Ok None | Error _ -> Alcotest.fail "narrowing the same parent changed");
  Alcotest.(check int) "narrowing does not rebuild the index"
    batch.index_stats.index_builds narrowed.index_stats.index_builds;
  (match Request.narrow ~render:(fun _ -> Alcotest.fail "single row rendered again") ~ledger narrowed with
   | Ok None -> () | Ok (Some _) | Error _ -> Alcotest.fail "indivisible fact was dropped or truncated");
  (match Request.narrow ~render:(fun _ -> Error "render unavailable") ~ledger batch with
   | Error (Request.Render_failed _) -> ()
   | Ok _ | Error (Request.Invalid_limit | Index_unavailable _ | Invalid_batch _ | Measure_failed _
                  | Exceeds_frame _ | Invalid_size _) ->
     Alcotest.fail "narrow render failure hidden")

let test_no_change_does_not_render_or_search () =
  let render_calls = ref 0 in
  let result = Request.prepare ~previous_claims:Ledger.Fact_map.empty ~neighbor_limit:2
      ~render:(fun json -> incr render_calls; render json)
      ~ledger:Ledger.empty ~current:[pending "writer" "a fact"] ~pending:[]
      ~size:Request.Fill_frame ~frame:max_int ~measure:(fun _ -> Ok 0) in
  (match result with Ok None -> () | Ok (Some _) | Error _ -> Alcotest.fail "no change built a request");
  Alcotest.(check int) "render was not called" 0 !render_calls

let test_many_facts_drain_oldest_first_after_size_refusals () =
  let facts = List.init 40 (fun i -> pending ("keeper-" ^ string_of_int i)
      ("A changed claim number " ^ string_of_int i)) in
  let rec narrow_to_single batch =
    match Request.narrow ~render ~ledger:Ledger.empty batch with
    | Ok None -> batch
    | Ok (Some smaller) -> narrow_to_single smaller
    | Error error -> Alcotest.fail (Request.error_to_string error) in
  let rec drain classified remaining =
    match remaining with
    | [] -> List.rev classified
    | _ :: _ ->
      let batch = narrow_to_single (get (Request.prepare ~previous_claims:Ledger.Fact_map.empty ~neighbor_limit:0 ~render ~ledger:Ledger.empty
        ~current:facts ~pending:remaining ~size:Request.Fill_frame ~frame:max_int ~measure:(fun _ -> Ok 0))) in
      (match batch.selected with
       | [fact] -> drain (fact :: classified) (List.filter (fun other -> other <> fact) remaining)
       | [] | _ :: _ :: _ -> Alcotest.fail "a provider-refused batch must reach one complete fact") in
  Alcotest.(check bool) "every fact is classified, oldest first" true (drain [] facts = facts)

let test_model_answer_uses_request_local_ids () =
  let batch = prepare [changed; second] in
  let id_of = local_id batch in
  let row id kind value = `Assoc ["fact_id", `String id; "kind", `String kind; "value", `String value] in
  let answer rows = `Assoc ["decisions", `List rows] in
  let valid = answer [row (id_of changed) "join_claim" "c1"; row (id_of second) "join_conflict" "x1"] in
  let assignments = match Decision.decode ~batch valid with
    | Ok values -> values | Error detail -> Alcotest.fail detail in
  Alcotest.(check bool) "local ids map back to ledger identities" true
    (assignments = [{ Ledger.fact = changed.fact; decision = Ledger.Join_claim "c-release" };
                    { fact = second.fact; decision = Ledger.Join_conflict "x-release" }]);
  (match Ledger.apply ledger ~selected:batch.selected assignments with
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
  refused "unknown action" (answer [row (id_of changed) "magic" "one"; row (id_of second) "exclude" "two"])

(* A fact an answer revised from an earlier fact names the claims that
   earlier fact supported (RFC shared-ledger-keeps-support-through-molt-and-revise
   §3.2). The request lists them in its claim table even when no neighbor
   belongs to them, names them on the fact's row, accepts a join to one, and
   restores them from its snapshot. *)
let test_a_revised_fact_names_its_previous_claims () =
  let previous_claims = Ledger.Fact_map.singleton changed.fact [ "c-unrelated" ] in
  let batch =
    get (Request.prepare ~previous_claims ~neighbor_limit:3 ~render ~ledger ~current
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
  let answer = `Assoc ["decisions", `List
    [ `Assoc ["fact_id", `String (local_id batch changed); "kind", `String "join_claim"; "value", `String local_claim]
    ; `Assoc ["fact_id", `String (local_id batch second); "kind", `String "exclude"; "value", `String "out of scope"] ]] in
  (match Decision.decode ~batch answer with
   | Ok assignments ->
     Alcotest.(check bool) "a join to the previous claim maps back to its ledger id" true
       (List.mem { Ledger.fact = changed.fact; decision = Ledger.Join_claim "c-unrelated" } assignments)
   | Error detail -> Alcotest.fail detail);
  let snapshot = Request.batch_to_json batch in
  match Request.batch_of_json ~ledger ~render snapshot with
  | Ok restored ->
    Alcotest.check json "the snapshot keeps the previous claims" snapshot (Request.batch_to_json restored);
    Alcotest.(check (list string)) "the restored row names the ledger claim" [ "c-unrelated" ]
      (match List.find_opt (fun (row : Request.row) -> row.fact = changed) restored.rows with
       | Some row -> row.previous_claims
       | None -> Alcotest.fail "the restored batch lost the revised fact")
  | Error error -> Alcotest.fail (Request.error_to_string error)

let test_snapshot_is_bound_to_the_captured_ledger () =
  let batch = prepare [changed; second] in
  let snapshot = Request.batch_to_json batch in
  (match Request.batch_of_json ~ledger ~render snapshot with
   | Ok restored -> Alcotest.check json "snapshot round trip" snapshot (Request.batch_to_json restored)
   | Error error -> Alcotest.fail (Request.error_to_string error));
  let replace key value = function
    | `Assoc fields -> `Assoc (List.map (fun (name, old) -> name, if name = key then value else old) fields)
    | _ -> Alcotest.fail "expected an object" in
  let map_list key f node = replace key (`List (List.map f (member key node |> to_list))) node in
  let refused label ?(against = ledger) tampered =
    match Request.batch_of_json ~ledger:against ~render tampered with
    | Error (Request.Invalid_batch _) -> ()
    | Ok _ | Error (Request.Invalid_limit | Render_failed _ | Index_unavailable _ | Measure_failed _
                   | Exceeds_frame _ | Invalid_size _) ->
      Alcotest.fail (label ^ " was restored") in
  let input = member "input" snapshot in
  Alcotest.check json "a frame-filled batch has no count bound" `Null (member "up_to" snapshot);
  refused "a zero fact count" (replace "up_to" (`Int 0) snapshot);
  refused "a fact count below the facts it selected" (replace "up_to" (`Int 1) snapshot);
  refused "a fact count written as text" (replace "up_to" (`String "3") snapshot);
  refused "a changed membership" (replace "input" (map_list "facts" (fun fact ->
    if member "member_of" fact = `String "c1" then replace "member_of" `Null fact else fact) input) snapshot);
  refused "a changed claim text" (replace "input" (map_list "claims" (fun claim ->
    replace "claim" (`String "Changed claim prose") claim) input) snapshot);
  refused "a claim id pointing elsewhere" (map_list "claims" (fun pair ->
    replace "claim_id" (`String "c-unrelated") pair) snapshot);
  refused "a changed selected claim" (replace "input" (map_list "facts" (fun fact ->
    if member "id" fact = `String "f1" then replace "claim" (`String "Changed selected prose") fact else fact)
    input) snapshot);
  (* Both rebuild to the same input, so only the row checks can refuse them. *)
  let selected_rows f =
    replace "input" (replace "new_facts" (`List (f (member "new_facts" input |> to_list))) input) snapshot in
  refused "a row that repeats a neighbor" (selected_rows (function
    | first :: rest ->
      let neighbors = match member "neighbors" first |> to_list with
        | neighbor :: others -> neighbor :: neighbor :: others
        | [] -> Alcotest.fail "the first selected row needs a neighbor" in
      replace "neighbors" (`List neighbors) first :: rest
    | [] -> Alcotest.fail "expected a selected row"));
  refused "a fact selected twice" (selected_rows (function
    | first :: rest -> first :: first :: rest
    | [] -> Alcotest.fail "expected a selected row"));
  let disposed = ledger_of (`Assoc [
    "schema", `String "workspace.memory.ledger.v1";
    "claims", `List [`Assoc ["claim_id", `String "c-release"; "claim", `String "The release evidence is ready"];
                     `Assoc ["claim_id", `String "c-unrelated"; "claim", `String unrelated.claim]];
    "conflicts", `List [`Assoc ["conflict_id", `String "x-release";
                                "description", `String "Conflicting release evidence"]];
    "facts", `List [ledger_member shared "claim" "claim_id" "c-release";
                    ledger_member disputed "conflict" "conflict_id" "x-release";
                    ledger_member unrelated "claim" "claim_id" "c-unrelated";
                    ledger_member changed "claim" "claim_id" "c-release"]]) in
  refused "a selected fact the captured ledger already classified" ~against:disposed snapshot;
  refused "the same snapshot against an empty ledger" ~against:Ledger.empty snapshot

let test_first_batch_fills_the_frame_with_the_oldest_facts () =
  let facts = List.init 40 (fun i -> pending ("keeper-" ^ string_of_int i)
      ("Changed claim number " ^ string_of_int i)) in
  (* Stands in for the host's measure (the submit it would send) with a fixed
     size per selected fact, so the frame is a number of facts. *)
  let per_fact = 100 in
  let within ?(measure = fun (batch : Request.batch) -> Ok (per_fact * List.length batch.rows)) frame =
    Request.prepare ~previous_claims:Ledger.Fact_map.empty ~neighbor_limit:1 ~render ~ledger:Ledger.empty ~current:facts ~pending:facts
      ~size:Request.Fill_frame ~frame ~measure in
  let batch = get (within ((5 * per_fact) + (per_fact / 2))) in
  Alcotest.(check bool) "the five oldest facts fill a five-fact frame" true (batch.selected = List.take 5 facts);
  Alcotest.(check bool) "ranking stops at the first size that does not fit" true
    (batch.index_stats.queries_executed <= 2 * List.length batch.selected);
  Alcotest.(check int) "one index table serves the whole preparation" 1 batch.index_stats.index_builds;
  Alcotest.(check int) "a frame that holds every fact takes them all" 40
    (List.length (get (within (40 * per_fact))).selected);
  (match within (per_fact - 1) with
   | Error (Request.Exceeds_frame { fact; bytes; frame }) ->
     Alcotest.(check bool) "the refusal names the oldest fact" true (fact = (List.hd facts).fact);
     Alcotest.(check (pair int int)) "with its measured size and the frame" (per_fact, per_fact - 1) (bytes, frame)
   | Ok _ | Error (Request.Invalid_limit | Render_failed _ | Index_unavailable _ | Invalid_batch _
                  | Measure_failed _ | Invalid_size _) ->
     Alcotest.fail "a fact larger than the frame was not refused");
  (match within ~measure:(fun _ -> Error "no request") max_int with
   | Error (Request.Measure_failed _) -> ()
   | Ok _ | Error (Request.Invalid_limit | Render_failed _ | Index_unavailable _ | Invalid_batch _
                  | Exceeds_frame _ | Invalid_size _) ->
     Alcotest.fail "a failed measure was not reported")

let test_next_batch_takes_at_most_the_answered_size () =
  let facts = List.init 40 (fun i -> pending ("keeper-" ^ string_of_int i)
      ("Changed claim number " ^ string_of_int i)) in
  let per_fact = 100 in
  let measure (batch : Request.batch) = Ok (per_fact * List.length batch.rows) in
  let within size frame =
    Request.prepare ~previous_claims:Ledger.Fact_map.empty ~neighbor_limit:1 ~render ~ledger:Ledger.empty ~current:facts ~pending:facts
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
  Alcotest.(check bool) "the batch keeps the size it was prepared for, not what the frame held" true
    (batch.size = Request.Up_to 6);
  (match Request.narrow ~render ~ledger:Ledger.empty batch with
   | Ok (Some child) -> Alcotest.(check bool) "a narrowed child keeps its parent's size" true
                          (child.size = Request.Up_to 6)
   | Ok None | Error _ -> Alcotest.fail "a five-row batch did not narrow");
  (match Request.batch_of_json ~ledger:Ledger.empty ~render (Request.batch_to_json batch) with
   | Ok restored -> Alcotest.(check bool) "the snapshot keeps the size" true (restored.size = Request.Up_to 6)
   | Error error -> Alcotest.fail (Request.error_to_string error));
  Alcotest.(check int) "an answered size above the backlog takes the backlog" 40
    (List.length (get (within (Request.Up_to 100) every_fact)).selected);
  (match within (Request.Up_to 4) (per_fact - 1) with
   | Error (Request.Exceeds_frame { fact; _ }) ->
     Alcotest.(check bool) "the frame still refuses an oldest fact it cannot hold" true
       (fact = (List.hd facts).fact)
   | Ok _ | Error (Request.Invalid_limit | Render_failed _ | Index_unavailable _ | Invalid_batch _
                  | Measure_failed _ | Invalid_size _) ->
     Alcotest.fail "an answered size bypassed the frame");
  (match within (Request.Up_to 0) every_fact with
   | Error (Request.Invalid_size 0) -> ()
   | Ok _ | Error (Request.Invalid_limit | Render_failed _ | Index_unavailable _ | Invalid_batch _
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
    Request.prepare ~previous_claims:Ledger.Fact_map.empty ~neighbor_limit:5 ~render
      ~ledger:Ledger.empty ~current:facts ~pending:facts
      ~size:Request.Fill_frame ~frame ~measure
  in
  let batch = get (prepare 260) in
  (match batch.rows with
   | [ row ] ->
     Alcotest.(check bool) "keeps the oldest pending fact" true (row.fact = List.hd facts);
     Alcotest.(check int) "trims ranked neighbors to fit the frame" 2 (List.length row.neighbors)
   | _ -> Alcotest.fail "expected a single-row trimmed batch");
  (match prepare 90 with
   | Error (Request.Exceeds_frame { fact; bytes; frame }) ->
     Alcotest.(check bool) "names the oldest fact when zero neighbors still overflow" true
       (fact = (List.hd facts).fact);
     Alcotest.(check int) "reports the requested frame" 90 frame;
     Alcotest.(check int) "reports measured zero-neighbor size" 100 bytes
   | Ok _ | Error (Request.Invalid_limit | Render_failed _ | Index_unavailable _ | Invalid_batch _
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
  Request.prepare ~previous_claims:Ledger.Fact_map.empty ~neighbor_limit:3 ~render ~ledger ~current ~pending:[changed; second]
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
    Alcotest.check json "pool placement preserves the complete captured batch"
      (Request.batch_to_json expected) (Request.batch_to_json actual))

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
                       ; Alcotest.test_case "no change is silent" `Quick
                         test_no_change_does_not_render_or_search
                       ; Alcotest.test_case "model answer uses request-local ids" `Quick
                         test_model_answer_uses_request_local_ids
                       ; Alcotest.test_case "a revised fact names its previous claims" `Quick
                           test_a_revised_fact_names_its_previous_claims
                       ; Alcotest.test_case "snapshot is bound to the captured ledger" `Quick
                         test_snapshot_is_bound_to_the_captured_ledger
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
                         test_preparation_cancellation_joins_callback_cleanup]
    ; "provider refusal", [Alcotest.test_case "narrow keeps the oldest half" `Quick
                            test_narrow_keeps_the_oldest_half_and_its_context
                          ; Alcotest.test_case "many changes drain oldest first" `Quick
                            test_many_facts_drain_oldest_first_after_size_refusals] ]
