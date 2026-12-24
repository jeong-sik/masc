(* What the companion wrote reaches the Lane whole, and a snapshot whose state
   and evidence contradict each other does not. *)
module U = Yojson.Safe.Util

let digest c = `String (String.make 64 c)
let audio = `Assoc [ "uri", `String "file:///audio.wav"; "sha256", digest 'a' ]
let kept = `Assoc [ "uri", `String "masc-lane-blob://c"; "sha256", digest 'c' ]
let selection = `Assoc [ "name", `String "Retrologue"; "plugin_path", `String "/synth.vst3" ]
let rendered = `Assoc [ "midi_sha256", digest 'b'; "wav_sha256", digest 'a'; "output_path", `String "/out.wav" ]

let phrase ?(evidence = [ audio ]) ?(render = rendered) ?(more = []) state =
  `Assoc [ "id", `String "session:7"; "kind", `String "vst_phrase"; "observed_at", `Int 1234; "actor", `Null;
           "evidence", `List evidence;
           "fields", `Assoc ([ "state", `String state; "selection", selection; "render", render ] @ more) ]

let observe observations =
  let source = `Assoc [
      "source_id", `String "vst-phrase"; "incarnation", `String "session"; "cursor", `String "7";
      "complete", `Bool true; "detail", `String "Latest"; "snapshot_evidence", kept;
      "observations", `List observations ] in
  Result.bind (Addon_worker.sources_of_json (`List [ source ])) Vst_phrase_worker.observe

let shown observations = match observe observations with
  | Error reason -> Alcotest.fail reason
  | Ok output ->
    let coverage = List.hd (U.to_list (U.member "coverage" output)) in
    U.to_list (U.member "rows" output), U.member "complete" coverage, U.member "detail" coverage

let json = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal

let a_phrase_is_shown_whole () =
  let rows, complete, detail = shown [ phrase "rendered" ] in
  let row = List.hd rows in
  let field key = U.member key (U.member "fields" row) in
  Alcotest.check json "kind" (`String "value") (U.member "kind" row);
  Alcotest.check json "title" (`String "Retrologue: rendered") (U.member "title" row);
  Alcotest.check json "subject" (digest 'b') (U.member "subject_id" row);
  Alcotest.check json "evidence" (`List [ audio ]) (U.member "evidence" row);
  Alcotest.check json "selection" selection (field "selection");
  Alcotest.check json "render" rendered (field "render");
  Alcotest.check json "complete" (`Bool true) complete;
  Alcotest.check json "detail" (`String "Latest") detail

let what_is_not_a_phrase_leaves_the_source_incomplete () =
  let rows, complete, detail = shown [ phrase "rendered"; `Assoc [ "kind", `String "other" ] ] in
  Alcotest.(check int) "the phrase is shown" 1 (List.length rows);
  Alcotest.check json "incomplete" (`Bool false) complete;
  Alcotest.check json "and says why" (`String "Latest; Kinds outside this package: other") detail;
  let rows, complete, _ = shown [] in
  Alcotest.(check int) "nothing to show" 0 (List.length rows);
  Alcotest.check json "an empty source is incomplete" (`Bool false) complete

let error = "error", `String "EEXIST"
let destination = "export_path", `String "/out.wav"

let evidence_agrees_with_the_state () =
  let accepted = [
    "an export at its destination", phrase "exported" ~more:[ destination ];
    "a failed export", phrase "export_failed" ~evidence:[] ~render:`Null ~more:[ destination; error ];
    "a failed export that cites the kept snapshot",
    phrase "export_failed" ~evidence:[ kept ] ~render:`Null ~more:[ destination; error ];
    "a failed render", phrase "failed" ~render:`Null ~more:[ error ] ] in
  let refused = [
    "an unknown state", phrase "audible";
    "a render without a digest", phrase "rendered" ~render:(`Assoc [ "midi_sha256", `String "x"; "wav_sha256", digest 'a' ]);
    "rendered without a render", phrase "rendered" ~render:`Null;
    "a failure without its error", phrase "failed";
    "an export somewhere else", phrase "exported" ~more:[ "export_path", `String "/other.wav" ];
    "a failed export that cites a file", phrase "export_failed" ~render:`Null ~more:[ destination; error ];
    "a failed export with a render", phrase "export_failed" ~evidence:[] ~more:[ destination; error ] ] in
  List.iter (fun (name, given) -> Alcotest.(check bool) name true (Result.is_ok (observe [ given ]))) accepted;
  List.iter (fun (name, given) -> Alcotest.(check bool) name true (Result.is_error (observe [ given ]))) refused

let () =
  Alcotest.run "vst phrase worker" [ "phrases", [
      Alcotest.test_case "a phrase is shown whole" `Quick a_phrase_is_shown_whole;
      Alcotest.test_case "what is not a phrase leaves the source incomplete" `Quick
        what_is_not_a_phrase_leaves_the_source_incomplete;
      Alcotest.test_case "evidence agrees with the state" `Quick evidence_agrees_with_the_state ] ]
