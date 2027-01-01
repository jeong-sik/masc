(** One GraphQL request reads each view. Only the explicit mutation writes
    the personal file. These cases use a real World ledger and private store. *)
open Masc
open Yojson.Safe.Util

module Review = World_memory_review

let operator = Masc_test_deps.operator_caller
let member_caller session =
  Masc_test_deps.gate_caller ~role:Masc_domain.Worker ~binding_id:session "member-reading"
;;

let run ~config ~caller ~reads_keeper ?variables_json query =
  let answer = Masc_test_graphql.handle_query ~config ~caller ~reads_keeper ~allow_mutations:true
      ?variables_json ~query () in
  match answer.status with
  | `Bad_request -> Alcotest.failf "invalid review operation: %s" answer.body
  | `OK -> Yojson.Safe.from_string answer.body
;;

let data answer =
  if member "errors" answer <> `Null then Alcotest.fail (Yojson.Safe.to_string answer);
  member "data" answer
;;

let read ~config ~caller ?(reads_keeper = Fun.const true) () =
  run ~config ~caller ~reads_keeper
    {|query MyRead {
        worldMemory {
          claims { claimId claim revision }
          log { ... on WorldMemoryLogAvailable { lastCommittedSeq } }
          myReviews { ...MyMark }
        }
        worldMemoryDiff(fromRev: 1) {
          ... on WorldMemoryDiff { myReviews { ...MyMark } }
        }
      }
      fragment MyMark on WorldMemoryReview { seq version generation decision changeId }|}
  |> data
;;

let reviews name value = value |> member name |> member "myReviews"
let now = reviews "worldMemory"
let past = reviews "worldMemoryDiff"
let entry seq rows = rows |> to_list |> List.find (fun row -> member "seq" row = `Int seq)
let decision row = row |> member "decision" |> to_string
let mark_id row = row |> member "changeId"
let seq row = row |> member "seq" |> to_int

let save ~config ~caller ?(reads_keeper = Fun.const true) ?(scope = "CURRENT") row choice =
  let variables_json =
    `Assoc [ "scope", `String scope; "seq", member "seq" row; "version", member "version" row
           ; "decision", `String choice; "previous", mark_id row ]
  in
  run ~config ~caller ~reads_keeper ~variables_json
    {|mutation Review($scope: WorldMemoryReviewScope!, $seq: Int!, $version: String!,
          $decision: WorldMemoryReviewDecision!, $previous: String) {
        saveWorldMemoryReview(scope: $scope, seq: $seq, version: $version,
            decision: $decision, expectedChangeId: $previous) {
          outcome review { seq version generation decision changeId }
        }
      }|}
;;

let expect outcome answer =
  let result = member "saveWorldMemoryReview" (data answer) in
  Alcotest.(check (option string)) "saveWorldMemoryReview.outcome is a non-null enum"
    (Some outcome) (member "outcome" result |> to_string_option);
  let review = member "review" result in
  Alcotest.(check bool) "only a committed decision has a receipt" (outcome = "SAVED") (review <> `Null);
  review
;;

let store = function
  | Ok value -> value
  | Error error -> Alcotest.fail (World_memory_db.error_to_string error)
;;

let put ~base_path ~fact_id claim =
  World_memory_facts.put ~base_path ~now:100. ~actor:"alpha" ~fact_id ~claim
    ~category:Keeper_memory_os_types.Fact ~facets:[] ~scope:"workspace"
    ~provenance:(Proposed_by { keeper_id = "alpha"; source_fact_ids = []; board_threads = [] })
    ~lifecycle:Working |> store
;;

let decisions ~base_path ~config =
  let desk = member_caller "desktop" and phone = member_caller "phone" in
  let fact = put ~base_path ~fact_id:"wf-harbour" "The pier opens at noon" in
  let first = read ~config ~caller:desk () in
  let before = entry fact.updated_seq (now first) in
  Alcotest.(check string) "merely opening the record is not a check" "UNREVIEWED" (decision before);
  Alcotest.(check bool) "no initial write" true (mark_id before = `Null);
  let later = save ~config ~caller:desk before "LATER" |> expect "SAVED" in
  let mobile = read ~config ~caller:phone () in
  Alcotest.(check bool) "another session of the same account sees both views and the same log head" true
    (entry fact.updated_seq (now mobile) = later && entry fact.updated_seq (past mobile) = later
     && member "log" (member "worldMemory" first) = member "log" (member "worldMemory" mobile));
  let other = entry fact.updated_seq (now (read ~config ~caller:(operator ()) ())) in
  Alcotest.(check string) "even another administrator has a separate list" "UNREVIEWED" (decision other);
  ignore (save ~config ~caller:(operator ()) later "CHECKED" |> expect "STALE");
  ignore (save ~config ~caller:desk before "CHECKED" |> expect "CONFLICT");
  let after_refusals = read ~config ~caller:desk () in
  Alcotest.(check bool) "the two refusals leave the original mark and change id intact" true
    (entry fact.updated_seq (now after_refusals) = later);
  let checked = save ~config ~caller:phone ~scope:"HISTORY" later "CHECKED" |> expect "SAVED" in
  Alcotest.(check string) "the chosen claim is checked" "CHECKED" (decision checked);
  let cleared = save ~config ~caller:desk checked "UNREVIEWED" |> expect "SAVED" in
  Alcotest.(check bool) "clearing cannot restore a stale first write" true
    (mark_id cleared <> `Null && mark_id checked <> mark_id cleared && member "generation" cleared = `Int 3);
  ignore (save ~config ~caller:phone before "LATER" |> expect "CONFLICT");
  let saved = save ~config ~caller:phone cleared "CHECKED" |> expect "SAVED" in
  let unavailable = read ~config ~caller:desk ~reads_keeper:(Fun.const false) () in
  Alcotest.(check bool) "a revoked reader sees neither marks nor their change ids" true
    (now unavailable = `List [] && past unavailable = `List []);
  List.iter (fun scope ->
    ignore (save ~config ~caller:desk ~reads_keeper:(Fun.const false) ~scope saved "LATER" |> expect "STALE"))
    [ "CURRENT"; "HISTORY" ];
  let next = put ~base_path ~fact_id:"wf-harbour" "The pier opens at dawn" in
  ignore (save ~config ~caller:desk saved "LATER" |> expect "STALE");
  let view = read ~config ~caller:desk () in
  Alcotest.(check string) "the next edition needs a fresh check" "UNREVIEWED"
    (decision (entry next.updated_seq (now view)));
  Alcotest.(check bool) "the old edition remains checked in the log" true
    (entry fact.updated_seq (past view) = saved);
  let second = put ~base_path ~fact_id:"wf-pilot" "The pier is closed" in
  let edge = World_memory_facts.add_edge ~base_path ~now:101. ~actor:"alpha"
      ~from_fact_id:second.fact_id ~to_fact_id:next.fact_id ~kind:Contradicts ~reason:"schedule" |> store in
  let relation = read ~config ~caller:desk () |> past |> entry edge.created_seq in
  ignore (save ~config ~caller:desk ~scope:"HISTORY" relation "LATER" |> expect "SAVED");
  let after = read ~config ~caller:desk () in
  Alcotest.(check string) "a relation is its own event" "LATER" (decision (entry edge.created_seq (past after)));
  Alcotest.(check bool) "the two endpoint claims are still unreviewed" true
    (List.for_all (fun row -> decision row = "UNREVIEWED") (now after |> to_list))
;;

let failures ~assert_forbidden ~base_path ~config =
  let caller = member_caller "desk" in
  let fact = put ~base_path ~fact_id:"wf-north" "Open only after inspection" in
  let original = read ~config ~caller () |> now |> entry fact.updated_seq in
  let player = { caller with Auth_gate.role = Masc_domain.Player } in
  assert_forbidden "a player cannot read personal marks"
    (run ~config ~caller:player ~reads_keeper:(Fun.const true) "{ worldMemory { myReviews { decision } } }");
  assert_forbidden "a player cannot change marks" (save ~config ~caller:player original "LATER");
  let pat_binding = Authz_types.Pat_binding.Pat
      { Authz_types.Pat_scope.scope = Authz_local_operator.mcp_pat_scope; expires_at = None } in
  let pat = Masc_test_deps.gate_caller ~pat_binding "member-reading" in
  let from_token = read ~config ~caller:pat () in
  Alcotest.(check bool) "a PAT sees the shared record without the account's decisions" true
    (now from_token = `Null && past from_token = `Null
     && List.length (member "worldMemory" from_token |> member "claims" |> to_list) = 1);
  assert_forbidden "the member's PAT cannot record a decision" (save ~config ~caller:pat original "CHECKED");
  let service_id = match Authz_types.Service_id.of_string "svc-memory" with
    | Ok id -> id | Error _ -> Alcotest.fail "service fixture" in
  let service = { (operator ()) with Auth_gate.principal = Authz_types.Principal.Service service_id } in
  assert_forbidden "a service cannot write an operator's decision" (save ~config ~caller:service original "CHECKED");
  Alcotest.(check bool) "service has no personal list" true (now (read ~config ~caller:service ()) = `Null);
  let owner = Option.get (Review.reader ~config caller) in
  let injected = ref false in
  let before_sync_rewrite_parent _ =
    injected := true;
    raise (Unix.Unix_error (Unix.EIO, "fsync", "injected post-publication failure"))
  in
  let io = Fs_compat.{ before_sync_parent = ignore; close_fd = Unix.close } in
  let request : Review.request = { scope = Current; seq = seq original
    ; version = member "version" original |> to_string; decision = Later; expected_change_id = None } in
  let attempt = Review.For_testing.set_with_rewrite_io ~io ~before_sync_rewrite_parent
      owner ~reads_keeper:(Fun.const true) request in
  Alcotest.(check bool) "publication is still uncertain after the rename" true
    (!injected && attempt = Error Review.Uncertain);
  let observed = read ~config ~caller () |> now |> entry fact.updated_seq in
  Alcotest.(check string) "reconcile by reading the resulting mark" "LATER" (decision observed);
  ignore (save ~config ~caller original "LATER" |> expect "CONFLICT");
  let directory = Filename.concat (Workspace.masc_dir config) Review.dirname in
  let file = Array.to_list (Sys.readdir directory) |> List.find (fun name -> Filename.check_suffix name ".json")
             |> Filename.concat directory in
  Alcotest.(check int) "private account file" 0o600 ((Unix.stat file).st_perm land 0o777);
  Out_channel.with_open_bin file (fun channel -> output_string channel "unreadable\n");
  let broken = read ~config ~caller () in
  Alcotest.(check bool) "an unreadable list is unknown, without hiding the shared text" true
    (now broken = `Null && past broken = `Null
     && (member "worldMemory" broken |> member "claims" |> to_list |> List.hd |> member "claim") = `String fact.claim);
  ignore (save ~config ~caller observed "CHECKED" |> expect "UNAVAILABLE")
;;
