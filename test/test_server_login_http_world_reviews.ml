(* A real session is what binds a review to a reader. Two people can read
   the very same World claim without sharing their reviews. The test login
   provider and both cookie jars are local to the disposable installation. *)
open Test_server_login_http_fixture

module Json = Yojson.Safe.Util
module Keeper = Masc.Auth_preview_keeper

let answer (reply : reply) =
  Alcotest.(check int) "HTTP request succeeded" 200 reply.status;
  let json = Yojson.Safe.from_string reply.body in
  (match Json.member "errors" json with
   | `Null -> ()
   | errors -> Alcotest.fail (Yojson.Safe.to_string errors));
  json
;;

let post t router browser path body =
  let headers = ("Content-Type", "application/json") :: changing ~csrf:(csrf_of t browser) () in
  send browser router ~meth:"POST" ~path ~headers ~body |> answer
;;

let add_claim t router owner =
  let path = Keeper.keepers_path in
  ignore (post t router owner path {|{"keeper_id":"harbour"}|});
  let listed = send owner router ~meth:"GET" ~path |> answer in
  let keeper =
    match Json.member "keepers" listed |> Json.to_list with
    | [ row ] -> Json.member "engine_name" row |> Json.to_string
    | _ -> Alcotest.fail "expected the new owner's Keeper"
  in
  match
    Masc.World_memory_facts.put ~base_path:t.base ~now:(Ptime.to_float_s start_instant)
      ~actor:keeper ~fact_id:"wf-harbour" ~claim:"The pier opens at noon"
      ~category:Masc.Keeper_memory_os_types.Fact ~facets:[] ~scope:"workspace"
      ~provenance:(Proposed_by { keeper_id = keeper; source_fact_ids = []; board_threads = [] }) ~lifecycle:Working
  with
  | Ok fact -> fact.updated_seq
  | Error error -> Alcotest.fail (Masc.World_memory_db.error_to_string error)
;;

let read router browser =
  let query =
    {|{ worldMemory {
       claims { claimId }
       myReviews { seq version decision changeId }
    } }|}
  in
  let path = "/graphql?query=" ^ Uri.pct_encode ~component:`Query_value query in
  let world =
    send browser router ~meth:"GET" ~path |> answer |> Json.member "data" |> Json.member "worldMemory"
  in
  Json.to_list (Json.member "claims" world), Json.to_list (Json.member "myReviews" world)
;;

let review ~seq router browser expected =
  match read router browser with
  | [ claim ], [ row ] ->
    Alcotest.(check string) "same claim" "wf-harbour" (Json.member "claimId" claim |> Json.to_string);
    Alcotest.(check int) "same edition" seq (Json.member "seq" row |> Json.to_int);
    Alcotest.(check string) "the reader's decision" expected (Json.member "decision" row |> Json.to_string);
    row
  | _ -> Alcotest.fail "expected the shared claim and its personal review"
;;

let save t router browser row decision =
  let query =
    {|mutation Mark($seq: Int!, $version: String!, $previous: String, $decision: WorldMemoryReviewDecision!) {
      saveWorldMemoryReview(scope: CURRENT, seq: $seq, version: $version,
          expectedChangeId: $previous, decision: $decision) {
        outcome review { seq version decision changeId }
      }
    }|}
  in
  let variables =
    `Assoc [ "seq", Json.member "seq" row; "version", Json.member "version" row
           ; "previous", Json.member "changeId" row; "decision", `String decision ]
  in
  let body = Yojson.Safe.to_string (`Assoc [ "query", `String query; "variables", variables ]) in
  post t router browser "/graphql" body |> Json.member "data" |> Json.member "saveWorldMemoryReview"
;;

let saved result =
  Alcotest.(check string) "review saved" "SAVED" (Json.member "outcome" result |> Json.to_string);
  Json.member "review" result
;;

let same_receipt label expected actual =
  let id mark = Json.member "changeId" mark |> Json.to_string in
  Alcotest.(check bool) label true (String.equal (id expected) (id actual))
;;

let exercise t router =
  let admin = fresh_browser () and owner = fresh_browser () in
  Alcotest.(check int) "admin joins" 200
    (sign_in t admin ~fields:[ "invite", admin_token ] ~user_id:2301).status;
  let (_ : string) =
    registration_of (register t admin ~csrf:(csrf_of t admin) {|{"provider":"github","user_id":2302}|})
  in
  Alcotest.(check int) "member joins" 200 (sign_in t owner ~user_id:2302).status;
  let seq = add_claim t router owner in
  let set_readers readers =
    let body = `Assoc [ "keeper_id", `String "harbour"
                      ; "readers", `String (Authz_keeper_event.readers_to_string readers) ] in
    ignore (post t router owner Keeper.readers_path (Yojson.Safe.to_string body))
  in
  set_readers Shared_pool;
  let check = review ~seq router in
  let later = save t router admin (check admin "UNREVIEWED") "LATER" |> saved in
  let checked = save t router owner (check owner "UNREVIEWED") "CHECKED" |> saved in
  let second = fresh_browser () in
  Alcotest.(check int) "same administrator on another browser" 200 (sign_in t second ~user_id:2301).status;
  same_receipt "the new session sees the same receipt" later (check second "LATER");

  (* A previously valid row cannot be used after the owner restricts the Keeper. *)
  set_readers Owner_only;
  Alcotest.(check bool) "withdraw the claim and the personal row together" true (read router admin = ([], []));
  let refused = save t router second later "UNREVIEWED" in
  Alcotest.(check string) "fresh access required" "STALE" (Json.member "outcome" refused |> Json.to_string);
  set_readers Shared_pool;
  let restored = check second "LATER" in
  same_receipt "the rejected cancellation did not write" later restored;
  let cleared = save t router second restored "UNREVIEWED" |> saved in
  same_receipt "the first session sees the cancellation" cleared (check admin "UNREVIEWED");
  same_receipt "the member's own receipt is unchanged" checked (check owner "CHECKED")
;;

let session_reviews () =
  with_installation (fun t ->
    let previous = Fs_compat.get_fs_opt () in
    Fun.protect
      ~finally:(fun () ->
        match previous with Some fs -> Fs_compat.set_fs fs | None -> Fs_compat.clear_fs ())
    @@ fun () ->
    Fs_compat.set_fs (Eio.Stdenv.fs t.env);
    Masc_test_deps.with_workspace t.base
    @@ fun () ->
    Eio.Switch.run (fun sw ->
      let state = Masc.Mcp_server.For_testing.create_state ~base_path:t.base in
      ignore (Masc.Workspace.init (Masc.Mcp_server.workspace_config state) ~agent_name:None);
      with_unified_router ~t ~sw ~state (exercise t)))
;;

let suites =
  [ "personal World reviews",
    [ Alcotest.test_case "new session, two readers and a withdrawn claim" `Quick session_reviews ] ]
;;
