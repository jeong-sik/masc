module W = Radio_recording_wire

let expected_names_line =
  {|{"names":{"op":["plan","select","pair","split"],"reference":["source","artist","title","channel","duration_s","isrc"],"candidate":["id","artist","title","raw_title","channel","duration_s","isrc","playable"],"upload":["title","uploader"],"source":["apple_music","spotify","youtube","soundcloud","local","vault"],"tier":["tier_isrc","tier_1","tier_swapped","tier_2"],"artist_evidence":["primary_artist","cross_script_channel_alias","swapped_youtube_credit"],"title_evidence":["isrc_verified","exact_normalized","core_title","bilingual_inner","extended_tail_exact","extended_tail_edition_core"],"rejection":["derivative_only_reference","unmeasured_reference_duration","excluded_candidate","not_playable","unmeasured_candidate_duration","isrc_mismatch","duration_exceeded","edition_incompatible","artist_mismatch","title_mismatch"],"pair":["both","first","second"]}}|}

let json = Yojson.Safe.to_string
let err reason = json (`Assoc [ ("error", `String reason) ])

let ref_obj ?(source = "youtube") ?(channel = `Null) ?(isrc = `Null) ~artist ~title duration_s =
  `Assoc
    [
      ("source", `String source);
      ("artist", `String artist);
      ("title", `String title);
      ("channel", channel);
      ("duration_s", `Int duration_s);
      ("isrc", isrc);
    ]

let cand_obj ?(isrc = `Null) ?(raw_title = `Null) ?(channel = `Null) ?(playable = true) ~id ~artist ~title duration_s =
  `Assoc
    [
      ("id", `String id);
      ("artist", `String artist);
      ("title", `String title);
      ("raw_title", raw_title);
      ("channel", channel);
      ("duration_s", `Int duration_s);
      ("isrc", isrc);
      ("playable", `Bool playable);
    ]

let plan_line reference = json (`Assoc [ ("op", `String "plan"); ("reference", reference) ])

let select_line ?(excluded = []) ?(preferred_isrc = `Null) reference candidates =
  json
    (`Assoc
      [
        ("op", `String "select");
        ("reference", reference);
        ("excluded_ids", `List (List.map (fun s -> `String s) excluded));
        ("preferred_isrc", preferred_isrc);
        ("candidates", `List candidates);
      ])

let test_names_line_exact () =
  Alcotest.(check string) "exact names_line contract" expected_names_line W.names_line

let test_plan_roundtrip () =
  let repaired =
    ref_obj
      ~channel:(`String "Some Random Channel")
      ~artist:"\"Mad World\" (feat. Gary Jules)"
      ~title:"Official Music Video"
      190
  in
  (match Yojson.Safe.from_string (W.answer (plan_line repaired)) with
   | `Assoc [ ("plan", `Assoc fields) ] ->
       Alcotest.(check bool)
         "repaired effective artist"
         true
         (List.assoc_opt "effective_artist" fields = Some (`String "Gary Jules"));
       (match List.assoc_opt "swapped_credit" fields with
        | Some (`List [ `String _; `String _ ]) -> ()
        | Some _ | None -> Alcotest.fail "expected swapped_credit 2-element list")
   | _ -> Alcotest.fail "expected plan response");
  let cover = ref_obj ~artist:"Singer" ~title:"Song (Cover)" 200 in
  Alcotest.(check string)
    "derivative rejected"
    (json (`Assoc [ ("rejected", `String "derivative_only_reference") ]))
    (W.answer (plan_line cover));
  let unmeasured_zero = ref_obj ~artist:"Singer" ~title:"Song" 0 in
  Alcotest.(check string)
    "duration 0 rejected by domain"
    (json (`Assoc [ ("rejected", `String "unmeasured_reference_duration") ]))
    (W.answer (plan_line unmeasured_zero));
  let unmeasured_neg = ref_obj ~artist:"Singer" ~title:"Song" (-1) in
  Alcotest.(check string)
    "duration -1 rejected by domain"
    (json (`Assoc [ ("rejected", `String "unmeasured_reference_duration") ]))
    (W.answer (plan_line unmeasured_neg))

let test_select_roundtrip () =
  let r = ref_obj ~artist:"Amy Winehouse" ~title:"Me & Mr Jones" 154 in
  let c1 =
    cand_obj
      ~id:"apple:1440823840"
      ~artist:"Amy Winehouse"
      ~title:"Me & Mr Jones"
      ~isrc:(`String "GBUM70603492")
      153
  in
  let c2 = cand_obj ~id:"apple:bad" ~artist:"Other" ~title:"Me & Mr Jones" 153 in
  let reply = W.answer (select_line ~excluded:[] r [ c1; c2 ]) in
  match Yojson.Safe.from_string reply with
  | `Assoc [ ("winner", `Assoc w); ("evaluations", `List [ ev1; ev2 ]) ] ->
      Alcotest.(check bool) "winner id" true (List.assoc_opt "id" w = Some (`String "apple:1440823840"));
      Alcotest.(check bool) "winner tier" true (List.assoc_opt "tier" w = Some (`String "tier_1"));
      Alcotest.(check bool)
        "winner isrc"
        true
        (List.assoc_opt "isrc" w = Some (`String "GBUM70603492"));
      (match ev1 with
       | `Assoc [ ("id", `String "apple:1440823840"); ("accepted", `Assoc _) ] -> ()
       | _ -> Alcotest.fail "expected accepted ev1");
      (match ev2 with
       | `Assoc [ ("id", `String "apple:bad"); ("rejected", `String "artist_mismatch") ] -> ()
       | _ -> Alcotest.fail "expected rejected ev2")
  | _ -> Alcotest.failf "unexpected select reply: %s" reply

let test_video_fields () =
  let song = ref_obj ~source:"spotify" ~artist:"IU" ~title:"Palette" 217 in
  let live =
    cand_obj ~id:"live" ~artist:"IU" ~title:"Palette" ~raw_title:(`String "IU - Palette (Live)")
      ~channel:(`String "IU") 217
  in
  let topic = cand_obj ~id:"topic" ~artist:"IU" ~title:"Palette" ~channel:(`String "IU - Topic") 219 in
  let fan = cand_obj ~id:"fan" ~artist:"IU" ~title:"Palette" ~channel:(`String "Fan Uploads") 217 in
  match Yojson.Safe.from_string (W.answer (select_line song [ live; fan; topic ])) with
  | `Assoc
      [ ("winner", `Assoc w);
        ("evaluations", `List (`Assoc [ ("id", `String "live"); ("rejected", `String "edition_incompatible") ] :: _)) ] ->
      Alcotest.(check bool) "the Topic channel's video" true (List.assoc_opt "id" w = Some (`String "topic"))
  | reply -> Alcotest.failf "unexpected select reply: %s" (json reply)

let test_pair_roundtrip () =
  let line ?(extra = []) second_s =
    let side id isrc duration_s =
      cand_obj ~id ~isrc:(`String isrc) ~artist:"Artist" ~title:"Song" duration_s
    in
    json
      (`Assoc
        ([ ("op", `String "pair"); ("duration_s", `Int 200); ("first", side "apple:1" "USAAA2600001" 200);
           ("second", side "spotify:track:1" "USBBB2600002" second_s) ] @ extra))
  in
  let reply choice = json (`Assoc [ ("pair", `String choice) ]) in
  Alcotest.(check string) "a reissue stays" (reply "both") (W.answer (line 204));
  Alcotest.(check string) "another recording goes" (reply "first") (W.answer (line 212));
  Alcotest.(check string) "a pair has no other keys" (err {|request has an unknown key "excluded_ids"|})
    (W.answer (line ~extra:[ ("excluded_ids", `List []) ] 204))

let test_split_roundtrip () =
  let line uploads =
    let upload keys = `Assoc (List.map (fun (key, value) -> (key, `String value)) keys) in
    json (`Assoc [ ("op", `String "split"); ("uploads", `List (List.map upload uploads)) ])
  in
  Alcotest.(check string) "one answer for each upload, in order"
    {|{"splits":[{"artist":"IU","title":"Palette"},{"artist":"","title":"Song"}]}|}
    (W.answer (line [ [ ("title", "IU - Palette"); ("uploader", "Fan") ]; [ ("title", "Song"); ("uploader", "") ] ]));
  Alcotest.(check string) "no uploads" {|{"splits":[]}|} (W.answer (line []));
  Alcotest.(check string) "an upload has an uploader" (err "request.uploads[0] has no uploader")
    (W.answer (line [ [ ("title", "Song") ] ]));
  Alcotest.(check string) "an upload has no other keys" (err {|request.uploads[0] has an unknown key "track"|})
    (W.answer (line [ [ ("title", "Song"); ("uploader", ""); ("track", "Song") ] ]))

let test_strict_refusals () =
  let r = ref_obj ~artist:"A" ~title:"B" 180 in
  let check name expected line =
    Alcotest.(check string) name (err expected) (W.answer line)
  in
  check "invalid json" "the line is not JSON" "{oops";
  check "non-object" "request is not an object" "[]";
  check "duplicate key" {|request repeats key "op"|}
    (json (`Assoc [ ("op", `String "plan"); ("op", `String "select"); ("reference", r) ]));
  check "unknown top key" {|request has an unknown key "extra"|}
    (json (`Assoc [ ("op", `String "plan"); ("reference", r); ("extra", `Int 1) ]));
  check "missing op" "request has no op" (json (`Assoc [ ("reference", r) ]));
  check "unknown op" {|request.op has no value "bogus"|}
    (json (`Assoc [ ("op", `String "bogus"); ("reference", r) ]));
  check "invalid utf8 key" {|request has a non-UTF-8 key "\255"|}
    (json (`Assoc [ ("\xff", `Int 1) ]));
  check "invalid utf8 string" "request.reference.artist is not valid UTF-8"
    (plan_line (ref_obj ~artist:"\xff" ~title:"B" 180));
  check "invalid isrc" {|request.reference.isrc is not a valid ISRC "SHORT"|}
    (plan_line (ref_obj ~artist:"A" ~title:"B" ~isrc:(`String "SHORT") 180));
  check "float duration" "request.reference.duration_s is not an integer"
    (plan_line
       (`Assoc
         [
           ("source", `String "youtube");
           ("artist", `String "A");
           ("title", `String "B");
           ("channel", `Null);
           ("duration_s", `Float 180.5);
           ("isrc", `Null);
         ]));
  check "intlit overflow" "request.reference.duration_s is out of integer range"
    (plan_line
       (`Assoc
         [
           ("source", `String "youtube");
           ("artist", `String "A");
           ("title", `String "B");
           ("channel", `Null);
           ("duration_s", `Intlit "1180591620717411303424");
           ("isrc", `Null);
         ]));
  check "unknown candidate key" {|request.candidates[0] has an unknown key "extra"|}
    (select_line r
       [
         `Assoc
           [
             ("id", `String "c1");
             ("artist", `String "A");
             ("title", `String "B");
             ("raw_title", `Null);
             ("channel", `Null);
             ("duration_s", `Int 180);
             ("isrc", `Null);
             ("playable", `Bool true);
             ("extra", `Int 0);
           ];
       ])

let test_binary_stdio_recovery () =
  let r_plan = ref_obj ~artist:"The Marvelettes" ~title:"Please Mr. Postman (Remastered)" 149 in
  let r_sel = ref_obj ~artist:"Amy Winehouse" ~title:"Me & Mr Jones" 154 in
  let c_sel =
    cand_obj ~id:"apple:1440823840" ~artist:"Amy Winehouse" ~title:"Me & Mr Jones" 153
  in
  let out, into =
    Unix.open_process_args "../../../bin/masc_radio_recording.exe" [| "masc-radio-recording" |]
  in
  List.iter
    (fun line -> output_string into (line ^ "\n"))
    [ plan_line r_plan; "not json at all"; select_line r_sel [ c_sel ] ];
  close_out into;
  let lines = In_channel.input_lines out in
  (match Unix.close_process (out, into) with
   | Unix.WEXITED 0 -> ()
   | Unix.WEXITED code -> Alcotest.failf "binary exited %d" code
   | Unix.WSIGNALED sig_num -> Alcotest.failf "binary signaled %d" sig_num
   | Unix.WSTOPPED sig_num -> Alcotest.failf "binary stopped %d" sig_num);
  match lines with
  | [ names; p_reply; e_reply; s_reply ] ->
      Alcotest.(check string) "first line names" expected_names_line names;
      Alcotest.(check string) "bad json recovery" (err "the line is not JSON") e_reply;
      (match Yojson.Safe.from_string p_reply with
       | `Assoc [ ("plan", `Assoc _) ] -> ()
       | _ -> Alcotest.failf "unexpected plan line: %s" p_reply);
      (match Yojson.Safe.from_string s_reply with
       | `Assoc [ ("winner", `Assoc _); ("evaluations", `List [ _ ]) ] -> ()
       | _ -> Alcotest.failf "unexpected select line: %s" s_reply)
  | _ -> Alcotest.failf "expected 4 output lines, got %d" (List.length lines)

let test_binary_source_id () =
  let out =
    Unix.open_process_args_in
      "../../../bin/masc_radio_recording.exe"
      [| "masc-radio-recording"; "--source-id" |]
  in
  let lines = In_channel.input_lines out in
  let status = Unix.close_process_in out in
  match Radio_source_generated.stamp with
  | Some expected ->
      (match status with
       | Unix.WEXITED 0 -> ()
       | Unix.WEXITED code -> Alcotest.failf "binary --source-id exited %d" code
       | Unix.WSIGNALED sig_num -> Alcotest.failf "binary --source-id signaled %d" sig_num
       | Unix.WSTOPPED sig_num -> Alcotest.failf "binary --source-id stopped %d" sig_num);
      Alcotest.(check (list string)) "source id" [ expected ] lines
  | None ->
      (match status with
       | Unix.WEXITED 1 -> ()
       | Unix.WEXITED code -> Alcotest.failf "binary --source-id exited %d" code
       | Unix.WSIGNALED sig_num -> Alcotest.failf "binary --source-id signaled %d" sig_num
       | Unix.WSTOPPED sig_num -> Alcotest.failf "binary --source-id stopped %d" sig_num)

let () =
  Alcotest.run "radio_recording_wire"
    [
      ( "wire",
        [
          Alcotest.test_case "exact names_line" `Quick test_names_line_exact;
          Alcotest.test_case "plan roundtrip" `Quick test_plan_roundtrip;
          Alcotest.test_case "select roundtrip" `Quick test_select_roundtrip;
          Alcotest.test_case "a video's channel and full title" `Quick test_video_fields;
          Alcotest.test_case "pair roundtrip" `Quick test_pair_roundtrip;
          Alcotest.test_case "split roundtrip" `Quick test_split_roundtrip;
          Alcotest.test_case "strict refusals" `Quick test_strict_refusals;
          Alcotest.test_case "binary stdio and recovery" `Quick test_binary_stdio_recovery;
          Alcotest.test_case "binary source id" `Quick test_binary_source_id;
        ] );
    ]
