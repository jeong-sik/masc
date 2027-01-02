(* Wire decoding and GraphQL path tests for [Query.causalWaterfall] and
   [Query.reliabilityScorecard]. *)

open Masc_tui_protocol

let parse raw = Yojson.Safe.from_string raw

let contains_substring ~needle haystack =
  let nlen = String.length needle in
  let hlen = String.length haystack in
  let rec loop i =
    if i + nlen > hlen then false
    else if String.equal (String.sub haystack i nlen) needle then true
    else loop (i + 1)
  in
  if nlen = 0 then true else loop 0

let variables_part path =
  let marker = "&variables=" in
  let mlen = String.length marker in
  let plen = String.length path in
  let rec find i =
    if i + mlen > plen then ""
    else if String.equal (String.sub path i mlen) marker then
      String.sub path (i + mlen) (plen - i - mlen)
    else find (i + 1)
  in
  find 0

let test_causal_waterfall_path () =
  let path =
    Wire_causal_waterfall.causal_waterfall_path ~keeper:"alpha"
      ~turn_ref:"trace-1#42" ~max_depth:6 ~max_nodes:64 ()
  in
  Alcotest.(check bool) "starts with /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" path);
  Alcotest.(check bool) "carries operation name" true
    (contains_substring ~needle:"TuiCausalWaterfallQuery" path);
  Alcotest.(check bool) "carries variables" true
    (contains_substring ~needle:"&variables=" path);
  let vars = variables_part path in
  Alcotest.(check bool) "percent-encodes # in turnRef" true
    (contains_substring ~needle:"trace-1%2342" vars);
  Alcotest.(check bool) "full path variables include maxDepth" true
    (contains_substring ~needle:"maxDepth" vars);
  let minimal =
    Wire_causal_waterfall.causal_waterfall_path ~keeper:"beta"
      ~turn_ref:"t-1" ()
  in
  let min_vars = variables_part minimal in
  Alcotest.(check bool) "minimal path variables omit maxDepth" false
    (contains_substring ~needle:"maxDepth" min_vars);
  Alcotest.(check bool) "minimal path variables omit maxNodes" false
    (contains_substring ~needle:"maxNodes" min_vars)

let full_waterfall_json =
  {|{
    "data": {
      "causalWaterfall": {
        "rootId": "turn:alpha:tr#2",
        "scopeNotice": "Authorized workspace events only",
        "truncated": true,
        "nodes": [
          {
            "id": "turn:alpha:tr#2",
            "depth": 0,
            "keeper": "alpha",
            "kind": "TURN",
            "turnRef": "tr#2",
            "recordedAt": 1700000001.5,
            "requestLatencyMs": 420,
            "patchId": null,
            "cableId": null,
            "verificationId": null,
            "gap": null
          },
          {
            "id": "patch:p-1",
            "depth": 1,
            "keeper": "alpha",
            "kind": "PATCHBAY_PASSAGE",
            "turnRef": null,
            "recordedAt": 1700000002.0,
            "requestLatencyMs": null,
            "patchId": "p-1",
            "cableId": "c-9",
            "verificationId": null,
            "gap": null
          },
          {
            "id": "verif:v-7",
            "depth": 1,
            "keeper": "beta",
            "kind": "VERIFICATION",
            "turnRef": null,
            "recordedAt": 1700000003.0,
            "requestLatencyMs": null,
            "patchId": null,
            "cableId": null,
            "verificationId": "v-7",
            "gap": null
          },
          {
            "id": "gap:missing-1",
            "depth": 2,
            "keeper": "beta",
            "kind": "GAP",
            "turnRef": "tr#9",
            "recordedAt": null,
            "requestLatencyMs": null,
            "patchId": null,
            "cableId": null,
            "verificationId": null,
            "gap": "MISSING"
          },
          {
            "id": "gap:unreadable-1",
            "depth": 2,
            "keeper": "gamma",
            "kind": "GAP",
            "turnRef": "tr#10",
            "recordedAt": null,
            "requestLatencyMs": null,
            "patchId": null,
            "cableId": null,
            "verificationId": null,
            "gap": "UNREADABLE"
          }
        ],
        "edges": [
          { "parentId": "turn:alpha:tr#2", "childId": "patch:p-1", "kind": "PATCHBAY_DELIVERY" },
          { "parentId": "patch:p-1", "childId": "verif:v-7", "kind": "PATCHBAY_WAKE" },
          { "parentId": "turn:alpha:tr#2", "childId": "verif:v-7", "kind": "DELEGATION" },
          { "parentId": "verif:v-7", "childId": "turn:alpha:tr#2", "kind": "DELEGATE_COMPLETION" },
          { "parentId": "verif:v-7", "childId": "gap:missing-1", "kind": "VERIFICATION_SUBMISSION" },
          { "parentId": "verif:v-7", "childId": "gap:unreadable-1", "kind": "VERIFICATION_FOLLOWUP" }
        ]
      }
    }
  }|}

let test_decode_causal_waterfall_full () =
  match
    Wire_causal_waterfall.decode_causal_waterfall_read
      (parse full_waterfall_json)
  with
  | Ok (Wire_causal_waterfall.Waterfall_ready wf) ->
      Alcotest.(check string) "root_id" "turn:alpha:tr#2" wf.root_id;
      Alcotest.(check string) "scope_notice" "Authorized workspace events only"
        wf.scope_notice;
      Alcotest.(check bool) "truncated" true wf.truncated;
      Alcotest.(check int) "nodes count" 5 (List.length wf.nodes);
      Alcotest.(check int) "edges count" 6 (List.length wf.edges);
      let gap_missing = List.nth wf.nodes 3 in
      let gap_unreadable = List.nth wf.nodes 4 in
      Alcotest.(check bool) "GAP missing decoded" true
        (Wire_causal_waterfall.equal_node_kind gap_missing.kind
           Wire_causal_waterfall.Node_gap
        && Option.equal Wire_causal_waterfall.equal_gap_reason gap_missing.gap
             (Some Wire_causal_waterfall.Gap_missing));
      Alcotest.(check bool) "GAP unreadable decoded" true
        (Wire_causal_waterfall.equal_node_kind gap_unreadable.kind
           Wire_causal_waterfall.Node_gap
        && Option.equal Wire_causal_waterfall.equal_gap_reason
             gap_unreadable.gap
             (Some Wire_causal_waterfall.Gap_unreadable))
  | Ok (Wire_causal_waterfall.Waterfall_refused { message; _ }) ->
      Alcotest.fail ("unexpected refusal: " ^ message)
  | Error err -> Alcotest.fail ("unexpected decode error: " ^ err)

let test_decode_causal_waterfall_blank_scope_fallback () =
  let json =
    parse
      {|{
        "data": {
          "causalWaterfall": {
            "rootId": "turn:alpha:tr#1",
            "scopeNotice": "   ",
            "truncated": false,
            "nodes": [],
            "edges": []
          }
        }
      }|}
  in
  match Wire_causal_waterfall.decode_causal_waterfall_read json with
  | Ok (Wire_causal_waterfall.Waterfall_ready wf) ->
      Alcotest.(check string) "fallback fixed scope notice"
        Wire_causal_waterfall.default_scope_notice wf.scope_notice;
      Alcotest.(check bool) "truncated false" false wf.truncated
  | Ok (Wire_causal_waterfall.Waterfall_refused { message; _ }) ->
      Alcotest.fail ("unexpected refusal: " ^ message)
  | Error err -> Alcotest.fail ("unexpected decode error: " ^ err)

let test_decode_causal_waterfall_graphql_errors () =
  (* Match the exact GraphQL error shapes emitted by [Gql_field_error] /
     [Graphql_causal_waterfall]: FORBIDDEN, UNAVAILABLE (storage/discovery
     unavailability -> 503 retryable), KEEPER_ROSTER_UNAVAILABLE, and
     code-less [Failed] (invalid/noncanonical turnRef -> 400). *)
  let cases =
    [
      ( "FORBIDDEN"
      , {|{"data": null, "errors": [{"message": "forbidden", "extensions": {"code": "FORBIDDEN"}}]}|}
      , Wire_causal_waterfall.Error_forbidden );
      ( "UNAVAILABLE (Causal history unavailable)"
      , {|{"data": null, "errors": [{"message": "Causal history unavailable", "extensions": {"code": "UNAVAILABLE"}}]}|}
      , Wire_causal_waterfall.Error_unavailable );
      ( "KEEPER_ROSTER_UNAVAILABLE"
      , {|{"data": null, "errors": [{"message": "roster down", "extensions": {"code": "KEEPER_ROSTER_UNAVAILABLE"}}]}|}
      , Wire_causal_waterfall.Error_unavailable );
      ( "no extensions (Failed invalid turnRef)"
      , {|{"data": null, "errors": [{"message": "invalid turnRef"}]}|}
      , Wire_causal_waterfall.Error_invalid_request );
    ]
  in
  List.iter
    (fun (label, raw, expected) ->
      match Wire_causal_waterfall.decode_causal_waterfall_read (parse raw) with
      | Ok (Wire_causal_waterfall.Waterfall_refused { kind; _ }) ->
          Alcotest.(check bool) ("classified " ^ label) true (kind = expected)
      | Ok (Wire_causal_waterfall.Waterfall_ready _) ->
          Alcotest.fail ("expected refusal for " ^ label)
      | Error err -> Alcotest.fail ("unexpected decode error: " ^ err))
    cases

let test_decode_causal_waterfall_rejects_malformed () =
  let bad_cases =
    [
      ( "blank rootId"
      , {|{"data":{"causalWaterfall":{"rootId":"  ","scopeNotice":"ok","truncated":false,"nodes":[],"edges":[]}}}|}
      );
      ( "GAP missing gap reason"
      , {|{"data":{"causalWaterfall":{"rootId":"r1","scopeNotice":"ok","truncated":false,"nodes":[{"id":"g1","depth":1,"keeper":"a","kind":"GAP","turnRef":null,"recordedAt":null,"requestLatencyMs":null,"patchId":null,"cableId":null,"verificationId":null,"gap":null}],"edges":[]}}}|}
      );
      ( "TURN carrying gap reason"
      , {|{"data":{"causalWaterfall":{"rootId":"r1","scopeNotice":"ok","truncated":false,"nodes":[{"id":"t1","depth":0,"keeper":"a","kind":"TURN","turnRef":"tr#1","recordedAt":null,"requestLatencyMs":null,"patchId":null,"cableId":null,"verificationId":null,"gap":"MISSING"}],"edges":[]}}}|}
      );
      ( "negative depth"
      , {|{"data":{"causalWaterfall":{"rootId":"r1","scopeNotice":"ok","truncated":false,"nodes":[{"id":"t1","depth":-1,"keeper":"a","kind":"TURN","turnRef":"tr#1","recordedAt":null,"requestLatencyMs":null,"patchId":null,"cableId":null,"verificationId":null,"gap":null}],"edges":[]}}}|}
      );
      ( "negative latency"
      , {|{"data":{"causalWaterfall":{"rootId":"r1","scopeNotice":"ok","truncated":false,"nodes":[{"id":"t1","depth":0,"keeper":"a","kind":"TURN","turnRef":"tr#1","recordedAt":null,"requestLatencyMs":-5,"patchId":null,"cableId":null,"verificationId":null,"gap":null}],"edges":[]}}}|}
      );
      ( "blank edge parentId"
      , {|{"data":{"causalWaterfall":{"rootId":"r1","scopeNotice":"ok","truncated":false,"nodes":[],"edges":[{"parentId":"","childId":"c1","kind":"DELEGATION"}]}}}|}
      );
      ("missing data object", {|{}|});
    ]
  in
  List.iter
    (fun (label, raw) ->
      Alcotest.(check bool) ("rejects " ^ label) true
        (Result.is_error
           (Wire_causal_waterfall.decode_causal_waterfall_read (parse raw))))
    bad_cases

let test_reliability_scorecard_path () =
  let path = Wire_reliability_scorecard.reliability_scorecard_path in
  Alcotest.(check bool) "starts with /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" path);
  Alcotest.(check bool) "carries operation name" true
    (contains_substring ~needle:"TuiReliabilityScorecardQuery" path)

let available_scorecard_json =
  {|{
    "data": {
      "reliabilityScorecard": {
        "status": "AVAILABLE",
        "campaignId": "camp-2027-q1",
        "generatedAt": "2027-01-02T00:00:00Z",
        "officialExternal": {
          "suitesCount": 2,
          "safetyMeasured": 20,
          "safetyViolations": 1,
          "episodes": 24,
          "scoredEpisodes": 20,
          "unscoredEpisodes": 4,
          "passed": 17,
          "runPassRate": 0.85,
          "cohorts": [
            {
              "suiteId": "swe-bench-lite",
              "harness": "masc-harness",
              "arm": "keeper-v2",
              "profileKind": "official",
              "settingsId": "cfg-1",
              "datasetRevisions": ["rev-a", "rev-b"],
              "k": 3,
              "passAt1": 0.75,
              "passAtK": 0.90,
              "passHatK": 0.60,
              "episodes": 24,
              "scoredEpisodes": 20,
              "unscoredEpisodes": 4,
              "passed": 17,
              "runPassRate": 0.85
            }
          ]
        },
        "internalSmoke": {
          "suitesCount": 1,
          "safetyMeasured": 5,
          "safetyViolations": 0,
          "episodes": 5,
          "scoredEpisodes": 0,
          "unscoredEpisodes": 5,
          "passed": 0,
          "runPassRate": null,
          "cohorts": [
            {
              "suiteId": "smoke-fast",
              "harness": "smoke",
              "arm": "local",
              "profileKind": "internal_smoke",
              "settingsId": "smoke-cfg",
              "datasetRevisions": [],
              "k": 1,
              "passAt1": null,
              "passAtK": null,
              "passHatK": null,
              "episodes": 5,
              "scoredEpisodes": 0,
              "unscoredEpisodes": 5,
              "passed": 0,
              "runPassRate": null
            }
          ]
        }
      }
    }
  }|}

let test_decode_reliability_scorecard_available () =
  match
    Wire_reliability_scorecard.decode_reliability_scorecard_read
      (parse available_scorecard_json)
  with
  | Ok
      (Wire_reliability_scorecard.Scorecard_ready
        (Wire_reliability_scorecard.Available av)) ->
      Alcotest.(check (option string)) "campaign_id" (Some "camp-2027-q1")
        av.campaign_id;
      (match av.official_external with
      | Some off ->
          Alcotest.(check int) "official safety_violations" 1
            off.safety_violations;
          Alcotest.(check (option (float 0.0001))) "official run_pass_rate"
            (Some 0.85) off.run_pass_rate;
          Alcotest.(check int) "official cohorts" 1 (List.length off.cohorts)
      | None -> Alcotest.fail "expected official_external tier");
      (match av.internal_smoke with
      | Some sm ->
          Alcotest.(check int) "smoke safety_violations" 0 sm.safety_violations;
          Alcotest.(check bool) "smoke run_pass_rate is None (not 0.0)" true
            (Option.is_none sm.run_pass_rate);
          let c = List.hd sm.cohorts in
          Alcotest.(check bool) "smoke cohort pass_at_1 is None" true
            (Option.is_none c.pass_at_1)
      | None -> Alcotest.fail "expected internal_smoke tier")
  | Ok
      (Wire_reliability_scorecard.Scorecard_ready
        Wire_reliability_scorecard.Unavailable) ->
      Alcotest.fail "expected Available"
  | Ok (Wire_reliability_scorecard.Scorecard_refused { message; _ }) ->
      Alcotest.fail ("unexpected refusal: " ^ message)
  | Error err -> Alcotest.fail ("unexpected decode error: " ^ err)

let test_decode_reliability_scorecard_unavailable () =
  let json =
    parse
      {|{
        "data": {
          "reliabilityScorecard": {
            "status": "UNAVAILABLE",
            "campaignId": null,
            "generatedAt": null,
            "officialExternal": null,
            "internalSmoke": null
          }
        }
      }|}
  in
  match Wire_reliability_scorecard.decode_reliability_scorecard_read json with
  | Ok
      (Wire_reliability_scorecard.Scorecard_ready
        Wire_reliability_scorecard.Unavailable) ->
      ()
  | Ok
      (Wire_reliability_scorecard.Scorecard_ready
        (Wire_reliability_scorecard.Available _)) ->
      Alcotest.fail "expected Unavailable"
  | Ok (Wire_reliability_scorecard.Scorecard_refused { message; _ }) ->
      Alcotest.fail ("unexpected refusal: " ^ message)
  | Error err -> Alcotest.fail ("unexpected decode error: " ^ err)

let test_decode_reliability_scorecard_errors_and_malformed () =
  let error_cases =
    [
      ( "FORBIDDEN"
      , {|{"data": null, "errors": [{"message": "denied", "extensions": {"code": "FORBIDDEN"}}]}|}
      , Wire_reliability_scorecard.Error_forbidden );
      ( "UNAVAILABLE"
      , {|{"data": null, "errors": [{"message": "scorecard unavailable", "extensions": {"code": "UNAVAILABLE"}}]}|}
      , Wire_reliability_scorecard.Error_unavailable );
      ( "no extensions (Failed)"
      , {|{"data": null, "errors": [{"message": "bad request"}]}|}
      , Wire_reliability_scorecard.Error_invalid_request );
    ]
  in
  List.iter
    (fun (label, raw, expected) ->
      match
        Wire_reliability_scorecard.decode_reliability_scorecard_read (parse raw)
      with
      | Ok (Wire_reliability_scorecard.Scorecard_refused { kind; _ }) ->
          Alcotest.(check bool) ("scorecard error " ^ label) true
            (kind = expected)
      | Ok (Wire_reliability_scorecard.Scorecard_ready _) ->
          Alcotest.fail ("expected refusal for " ^ label)
      | Error err -> Alcotest.fail ("unexpected decode error: " ^ err))
    error_cases;
  let bad_cases =
    [
      ( "episodes mismatch"
      , {|{"data":{"reliabilityScorecard":{"status":"AVAILABLE","campaignId":null,"generatedAt":null,"officialExternal":{"suitesCount":1,"safetyMeasured":1,"safetyViolations":0,"episodes":10,"scoredEpisodes":4,"unscoredEpisodes":4,"passed":2,"runPassRate":0.5,"cohorts":[]},"internalSmoke":null}}}|}
      );
      ( "passed > scored"
      , {|{"data":{"reliabilityScorecard":{"status":"AVAILABLE","campaignId":null,"generatedAt":null,"officialExternal":{"suitesCount":1,"safetyMeasured":1,"safetyViolations":0,"episodes":5,"scoredEpisodes":5,"unscoredEpisodes":0,"passed":6,"runPassRate":0.5,"cohorts":[]},"internalSmoke":null}}}|}
      );
      ( "safetyViolations > safetyMeasured"
      , {|{"data":{"reliabilityScorecard":{"status":"AVAILABLE","campaignId":null,"generatedAt":null,"officialExternal":{"suitesCount":1,"safetyMeasured":2,"safetyViolations":3,"episodes":2,"scoredEpisodes":2,"unscoredEpisodes":0,"passed":1,"runPassRate":0.5,"cohorts":[]},"internalSmoke":null}}}|}
      );
      ( "rate out of [0,1]"
      , {|{"data":{"reliabilityScorecard":{"status":"AVAILABLE","campaignId":null,"generatedAt":null,"officialExternal":{"suitesCount":1,"safetyMeasured":2,"safetyViolations":0,"episodes":2,"scoredEpisodes":2,"unscoredEpisodes":0,"passed":1,"runPassRate":1.5,"cohorts":[]},"internalSmoke":null}}}|}
      );
      ( "cohort k < 1"
      , {|{"data":{"reliabilityScorecard":{"status":"AVAILABLE","campaignId":null,"generatedAt":null,"officialExternal":{"suitesCount":1,"safetyMeasured":1,"safetyViolations":0,"episodes":1,"scoredEpisodes":1,"unscoredEpisodes":0,"passed":1,"runPassRate":1.0,"cohorts":[{"suiteId":"s1","harness":"h","arm":"a","profileKind":"p","settingsId":"cfg","datasetRevisions":[],"k":0,"passAt1":1.0,"passAtK":1.0,"passHatK":1.0,"episodes":1,"scoredEpisodes":1,"unscoredEpisodes":0,"passed":1,"runPassRate":1.0}]},"internalSmoke":null}}}|}
      );
    ]
  in
  List.iter
    (fun (label, raw) ->
      Alcotest.(check bool) ("rejects " ^ label) true
        (Result.is_error
           (Wire_reliability_scorecard.decode_reliability_scorecard_read
              (parse raw))))
    bad_cases

let test_decode_repository_activity_turn_ref () =
  let make_activity change_fields =
    parse
      (Printf.sprintf
         {|{
           "ok": true,
           "data": {
             "repo_id": "masc",
             "window_hours": 24.0,
             "changes": [{
               "keeper": "alpha",
               "location": {"kind": "repo", "repo_id": "masc", "path": "lib/a.ml"},
               "change": {"kind": "write", "content": "let x = 1\n"},
               "line_evidence": null,
               "succeeded": true%s
             }],
             "incomplete": 0,
             "unattributed": 0
           }
         }|}
         change_fields)
  in
  (match
     Wire_infra.decode_repository_activity ~repo_id:"masc"
       (make_activity {|, "turn_ref": "trace-abc#42"|})
   with
  | Ok { changes = [ fc ]; _ } ->
      Alcotest.(check (option string)) "valid turn_ref decoded"
        (Some "trace-abc#42") fc.turn_ref
  | Ok { changes = ([] | _ :: _ :: _); _ } ->
      Alcotest.fail "expected one file change"
  | Error err -> Alcotest.fail ("unexpected decode error: " ^ err));
  (match
     Wire_infra.decode_repository_activity ~repo_id:"masc"
       (make_activity {|, "turn_ref": null|})
   with
  | Ok { changes = [ fc ]; _ } ->
      Alcotest.(check (option string)) "null turn_ref decoded as None" None
        fc.turn_ref
  | Ok { changes = ([] | _ :: _ :: _); _ } ->
      Alcotest.fail "expected one file change"
  | Error err -> Alcotest.fail ("unexpected decode error: " ^ err));
  (match
     Wire_infra.decode_repository_activity ~repo_id:"masc" (make_activity "")
   with
  | Ok { changes = [ fc ]; _ } ->
      Alcotest.(check (option string)) "omitted turn_ref decoded as None" None
        fc.turn_ref
  | Ok { changes = ([] | _ :: _ :: _); _ } ->
      Alcotest.fail "expected one file change"
  | Error err -> Alcotest.fail ("unexpected decode error: " ^ err));
  let invalid_cases =
    [
      ("blank turn_ref", {|, "turn_ref": "   "|});
      ("missing #turn suffix", {|, "turn_ref": "trace-only"|});
      ("non-canonical +turn", {|, "turn_ref": "tr#+1"|});
      ("negative turn", {|, "turn_ref": "tr#-1"|});
      ("empty trace id", {|, "turn_ref": "#3"|});
      ("non-string turn_ref", {|, "turn_ref": 42|});
    ]
  in
  List.iter
    (fun (label, extra) ->
      Alcotest.(check bool) ("rejects " ^ label) true
        (Result.is_error
           (Wire_infra.decode_repository_activity ~repo_id:"masc"
              (make_activity extra))))
    invalid_cases

let test_lsp_symbol_lookup_path () =
  let ask_all =
    Wire_infra.Lsp_symbol_lookup
      { keeper = "alpha"; symbol = "run_turn"; path = None }
  in
  let ask_scoped =
    Wire_infra.Lsp_symbol_lookup
      { keeper = "alpha"; symbol = "run_turn"; path = Some "lib/keeper" }
  in
  let ask_blank_path =
    Wire_infra.Lsp_symbol_lookup
      { keeper = "alpha"; symbol = "run_turn"; path = Some "   " }
  in
  let path_all = Wire_infra.lsp_question_path ask_all in
  Alcotest.(check string) "symbol lookup route without path"
    "/api/v1/lsp/symbol-lookup?keeper=alpha&symbol=run_turn" path_all;
  let path_scoped = Wire_infra.lsp_question_path ask_scoped in
  Alcotest.(check string) "symbol lookup route with encoded path"
    "/api/v1/lsp/symbol-lookup?keeper=alpha&symbol=run_turn&path=lib%2Fkeeper"
    path_scoped;
  Alcotest.(check string) "blank path omitted from query" path_all
    (Wire_infra.lsp_question_path ask_blank_path);
  Alcotest.(check string) "lsp_ask_keeper extracts keeper" "alpha"
    (Wire_infra.lsp_ask_keeper ask_all);
  Alcotest.(check bool) "equal_lsp_ask distinguishes path" false
    (Wire_infra.equal_lsp_ask ask_all ask_scoped);
  Alcotest.(check bool) "equal_lsp_ask reflexive" true
    (Wire_infra.equal_lsp_ask ask_scoped ask_scoped)

let test_decode_symbol_lookup_answer () =
  let full_json =
    {|{
      "ok": true,
      "data": {
        "symbol": "run_turn",
        "path": "lib/keeper",
        "definitions": [
          {
            "path": "lib/keeper/runner.ml",
            "line": 42,
            "declaration": "let run_turn ~keeper ctx =",
            "comment": "(* Execute one keeper turn. *)"
          },
          {
            "path": "lib/keeper/runner.mli",
            "line": 10,
            "declaration": null,
            "comment": null
          }
        ],
        "other_places": [
          { "path": "lib/keeper/loop.ml", "lines": [12, 88] }
        ],
        "truncated": true,
        "definitions_complete": false,
        "notes": ["ctags stopped at file limit"]
      }
    }|}
  in
  (match Wire_infra.decode_symbol_lookup_answer (parse full_json) with
  | Ok (Wire_infra.Lsp_symbol_lookup_result res) ->
      Alcotest.(check string) "symbol" "run_turn" res.symbol;
      Alcotest.(check (option string)) "path" (Some "lib/keeper") res.path;
      Alcotest.(check int) "definitions count" 2 (List.length res.definitions);
      let d0 = List.nth res.definitions 0 in
      Alcotest.(check string) "def0 path" "lib/keeper/runner.ml" d0.path;
      Alcotest.(check int) "def0 line" 42 d0.line;
      Alcotest.(check (option string)) "def0 declaration"
        (Some "let run_turn ~keeper ctx =") d0.declaration;
      Alcotest.(check (option string)) "def0 comment"
        (Some "(* Execute one keeper turn. *)") d0.comment;
      Alcotest.(check int) "other_places count" 1 (List.length res.other_places);
      let op0 = List.hd res.other_places in
      Alcotest.(check string) "other_places path" "lib/keeper/loop.ml" op0.path;
      Alcotest.(check (list int)) "other_places lines" [ 12; 88 ] op0.lines;
      Alcotest.(check bool) "truncated" true res.truncated;
      Alcotest.(check bool) "definitions_complete" false res.definitions_complete;
      Alcotest.(check (list string)) "notes" [ "ctags stopped at file limit" ]
        res.notes
  | Ok
      ( Wire_infra.Lsp_locations _
      | Wire_infra.Lsp_hover_text _
      | Wire_infra.Lsp_symbols _ ) ->
      Alcotest.fail "expected Lsp_symbol_lookup_result"
  | Error err -> Alcotest.fail ("unexpected decode error: " ^ err));
  let empty_json =
    {|{
      "ok": true,
      "data": {
        "symbol": "missing_sym",
        "path": null,
        "definitions": [],
        "other_places": [],
        "truncated": false,
        "definitions_complete": true,
        "notes": []
      }
    }|}
  in
  (match Wire_infra.decode_symbol_lookup_answer (parse empty_json) with
  | Ok (Wire_infra.Lsp_symbol_lookup_result res) ->
      Alcotest.(check (option string)) "null path" None res.path;
      Alcotest.(check int) "0 defs" 0 (List.length res.definitions);
      Alcotest.(check int) "0 other" 0 (List.length res.other_places);
      Alcotest.(check bool) "not truncated" false res.truncated;
      Alcotest.(check bool) "complete" true res.definitions_complete
  | Ok
      ( Wire_infra.Lsp_locations _
      | Wire_infra.Lsp_hover_text _
      | Wire_infra.Lsp_symbols _ ) ->
      Alcotest.fail "expected Lsp_symbol_lookup_result"
  | Error err -> Alcotest.fail ("unexpected decode error: " ^ err));
  let bad_cases =
    [
      ("ok=false", {|{"ok":false,"data":{"symbol":"x","path":null,"definitions":[],"other_places":[],"truncated":false,"definitions_complete":true,"notes":[]}}|});
      ("blank symbol", {|{"ok":true,"data":{"symbol":" ","path":null,"definitions":[],"other_places":[],"truncated":false,"definitions_complete":true,"notes":[]}}|});
      ("blank path", {|{"ok":true,"data":{"symbol":"x","path":"  ","definitions":[],"other_places":[],"truncated":false,"definitions_complete":true,"notes":[]}}|});
      ("definition line < 1", {|{"ok":true,"data":{"symbol":"x","path":null,"definitions":[{"path":"a.ml","line":0,"declaration":null,"comment":null}],"other_places":[],"truncated":false,"definitions_complete":true,"notes":[]}}|});
      ("other_places line < 1", {|{"ok":true,"data":{"symbol":"x","path":null,"definitions":[],"other_places":[{"path":"a.ml","lines":[0]}],"truncated":false,"definitions_complete":true,"notes":[]}}|});
      ("missing definitions_complete", {|{"ok":true,"data":{"symbol":"x","path":null,"definitions":[],"other_places":[],"truncated":false,"notes":[]}}|});
      ("missing notes", {|{"ok":true,"data":{"symbol":"x","path":null,"definitions":[],"other_places":[],"truncated":false,"definitions_complete":true}}|});
    ]
  in
  List.iter
    (fun (label, raw) ->
      Alcotest.(check bool) ("rejects " ^ label) true
        (Result.is_error (Wire_infra.decode_symbol_lookup_answer (parse raw))))
    bad_cases

let () =
  Alcotest.run "wire_causal_and_scorecard"
    [
      ( "causal_waterfall"
      , [
          Alcotest.test_case "graphql path encoding" `Quick
            test_causal_waterfall_path;
          Alcotest.test_case "decode full waterfall with all kinds & GAPs"
            `Quick test_decode_causal_waterfall_full;
          Alcotest.test_case "blank scopeNotice falls back to fixed banner"
            `Quick test_decode_causal_waterfall_blank_scope_fallback;
          Alcotest.test_case "typed GraphQL error classification" `Quick
            test_decode_causal_waterfall_graphql_errors;
          Alcotest.test_case "rejects malformed waterfall payloads" `Quick
            test_decode_causal_waterfall_rejects_malformed;
        ] );
      ( "reliability_scorecard"
      , [
          Alcotest.test_case "graphql path encoding" `Quick
            test_reliability_scorecard_path;
          Alcotest.test_case "decode AVAILABLE with separated tiers & None rates"
            `Quick test_decode_reliability_scorecard_available;
          Alcotest.test_case "decode UNAVAILABLE explicitly" `Quick
            test_decode_reliability_scorecard_unavailable;
          Alcotest.test_case "typed errors and malformed count/rate rejection"
            `Quick test_decode_reliability_scorecard_errors_and_malformed;
        ] );
      ( "repository_activity_turn_ref"
      , [
          Alcotest.test_case "decode nullable validated turn_ref" `Quick
            test_decode_repository_activity_turn_ref;
        ] );
      ( "lsp_symbol_lookup"
      , [
          Alcotest.test_case "symbol-lookup route query encoding & equality"
            `Quick test_lsp_symbol_lookup_path;
          Alcotest.test_case "strict decode of symbol-lookup response & rejections"
            `Quick test_decode_symbol_lookup_answer;
        ] );
    ]
