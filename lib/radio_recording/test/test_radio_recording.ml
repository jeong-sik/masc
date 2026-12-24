module R = Radio_recording
module L = Radio_recording_laws

let editions title = L.editions (R.text title)
let clean_artist_label credit = L.show (L.name_of (R.text credit))
let split_artist_tokens credit = List.map L.show (L.names (R.text credit))
let strip_leading_artist ~artist title =
  L.show (L.song_title R.normal (R.text artist) (R.text title))

let evaluate_candidate reference ~excluded_ids candidate =
  match (R.select_best reference ~excluded_ids ~preferred_isrc:None [ candidate ]).evaluations with
  | [ evaluation ] -> evaluation
  | evaluations -> Alcotest.failf "expected one evaluation, got %d" (List.length evaluations)

let isrc_exn s =
  match R.isrc_of_string s with
  | Some v -> v
  | None -> Alcotest.failf "expected valid ISRC for %S" s

let yt ?channel ?isrc ~artist ~title duration_s : R.reference_track =
  { source = Youtube; artist; title; channel; duration_s; isrc }

let cand ?isrc ?raw_title ?channel ?(playable = true) ~id ~artist ~title duration_s : R.candidate_track =
  { id; artist; title; raw_title; channel; duration_s; isrc; playable }

let expect_winner label (res : R.selection_result) expected_id expected_tier expected_ae expected_te =
  match res.winner with
  | None -> Alcotest.failf "%s: expected winner %s, got None" label expected_id
  | Some m ->
      Alcotest.(check string) (label ^ " id") expected_id m.candidate_id;
      Alcotest.(check string)
        (label ^ " tier")
        (R.match_tier_name expected_tier)
        (R.match_tier_name m.tier);
      Alcotest.(check string)
        (label ^ " artist_evidence")
        (R.artist_evidence_name expected_ae)
        (R.artist_evidence_name m.artist_evidence);
      Alcotest.(check string)
        (label ^ " title_evidence")
        (R.title_evidence_name expected_te)
        (R.title_evidence_name m.title_evidence)

let expect_rejected label (ev : R.evaluation) expected_reason =
  match ev with
  | R.Accepted m ->
      Alcotest.failf "%s: expected rejection %s, got Accepted %s" label
        (R.rejection_reason_name expected_reason)
        m.candidate_id
  | R.Rejected { reason; candidate_id = _ } ->
      Alcotest.(check string)
        (label ^ " reason")
        (R.rejection_reason_name expected_reason)
        (R.rejection_reason_name reason)

let test_smart_constructors () =
  let i = isrc_exn "  us-rc1-8904293 " in
  Alcotest.(check string) "normalized isrc" "USRC18904293" (R.isrc_to_string i);
  Alcotest.(check bool) "short isrc" true (Option.is_none (R.isrc_of_string "USRC1890429"));
  Alcotest.(check bool) "non-ascii isrc" true (Option.is_none (R.isrc_of_string "USRC1890429\xc3\xa9"))

let test_eight_radio24_tracks () =
  (* 1. CYcSiHRPYKA: Henry Mancini - Moon River (164s) *)
  let cyc =
    yt ~artist:"Henry Mancini" ~title:"Henry Mancini \"Moon River\" (Official Visualizer)" 164
  in
  let cyc_kr =
    cand ~id:"apple:256021353" ~artist:"\xed\x97\xa8\xeb\xa6\xac \xeb\xa7\xa8\xec\x8b\x9c\xeb\x8b\x88"
      ~title:"Moon River" ~isrc:(isrc_exn "USRC18904293") 162
  in
  let cyc_us =
    cand ~id:"apple:us" ~artist:"Henry Mancini" ~title:"Moon River"
      ~isrc:(isrc_exn "USRC18904293") 162
  in
  expect_winner "CYcSiHRPYKA US title match"
    (R.select_best cyc ~excluded_ids:[] ~preferred_isrc:None [ cyc_us ])
    "apple:us" Tier_1 AE_primary_artist TE_exact_normalized;
  expect_winner "CYcSiHRPYKA KR preferred ISRC"
    (R.select_best cyc ~excluded_ids:[] ~preferred_isrc:(Some (isrc_exn "USRC18904293")) [ cyc_kr ])
    "apple:256021353" Tier_isrc AE_primary_artist TE_isrc_verified;

  (* 2. 5cvg1qPoOXM: 너드커넥션 - 좋은 밤 좋은 꿈 (258s) via cross-script channel alias *)
  let nerd =
    yt ~channel:"Nerd Connection" ~artist:"\xeb\x84\x88\xeb\x93\x9c\xec\xbb\xa4\xeb\x84\xa5\xec\x85\x98"
      ~title:"\xec\xa2\x8b\xec\x9d\x80 \xeb\xb0\xa4 \xec\xa2\x8b\xec\x9d\x80 \xea\xbf\x88" 258
  in
  let nerd_apple =
    cand ~id:"apple:1738889871" ~artist:"Nerd Connection"
      ~title:"\xec\xa2\x8b\xec\x9d\x80 \xeb\xb0\xa4 \xec\xa2\x8b\xec\x9d\x80 \xea\xbf\x88"
      ~isrc:(isrc_exn "KRMIM2004811") 266
  in
  expect_winner "5cvg1qPoOXM cross-script capped Tier_2"
    (R.select_best nerd ~excluded_ids:[] ~preferred_isrc:None [ nerd_apple ])
    "apple:1738889871" Tier_2 AE_cross_script_channel_alias TE_exact_normalized;

  (* 3. U3e4AOd-DzE: 옥상달빛 / Okdal - 옥상달빛 OKDAL 「수고했어, 오늘도」 (180s) *)
  let okdal =
    yt ~artist:"\xec\x98\xa5\xec\x83\x81\xeb\x8b\xac\xeb\xb9\x9b / Okdal"
      ~title:"\xec\x98\xa5\xec\x83\x81\xeb\x8b\xac\xeb\xb9\x9b OKDAL \xe3\x80\x8c\xec\x88\x98\xea\xb3\xa0\xed\x96\x88\xec\x96\xb4, \xec\x98\xa4\xeb\x8a\x98\xeb\x8f\x84\xe3\x80\x8d" 180
  in
  let okdal_apple =
    cand ~id:"apple:1747652085" ~artist:"\xec\x98\xa5\xec\x83\x81\xeb\x8b\xac\xeb\xb9\x9b"
      ~title:"\xec\x88\x98\xea\xb3\xa0\xed\x96\x88\xec\x96\xb4, \xec\x98\xa4\xeb\x8a\x98\xeb\x8f\x84"
      ~isrc:(isrc_exn "KRA351303776") 179
  in
  expect_winner "U3e4AOd-DzE iterative prefix + quote unwrap"
    (R.select_best okdal ~excluded_ids:[] ~preferred_isrc:None [ okdal_apple ])
    "apple:1747652085" Tier_1 AE_primary_artist TE_exact_normalized;

  (* 4. YacrKDzDJo4: Tom Jobim Oficial - Samba de Uma Nota Só (181s) *)
  let jobim =
    yt ~channel:"Tom Jobim Oficial Artist Channel" ~artist:"Tom Jobim Oficial"
      ~title:"Samba de Uma Nota S\xc3\xb3" 181
  in
  let jobim_apple =
    cand ~id:"apple:jobim" ~artist:"Tom Jobim" ~title:"Samba de Uma Nota S\xc3\xb3" 181
  in
  Alcotest.(check string) "clean Oficial" "Tom Jobim" (clean_artist_label "Tom Jobim Oficial");
  Alcotest.(check string)
    "clean Oficial Artist Channel"
    "Tom Jobim"
    (clean_artist_label "Tom Jobim Oficial Artist Channel");
  expect_winner "YacrKDzDJo4 Oficial label"
    (R.select_best jobim ~excluded_ids:[] ~preferred_isrc:None [ jobim_apple ])
    "apple:jobim" Tier_1 AE_primary_artist TE_exact_normalized;

  (* 5. etSbOs3aUqI: "Mad World" (feat. Gary Jules) / Official Music Video (190s) *)
  let mad =
    yt ~channel:"Some Random Channel" ~artist:"\"Mad World\" (feat. Gary Jules)"
      ~title:"Official Music Video" 190
  in
  let mad_apple =
    cand ~id:"apple:208118932" ~artist:"Michael Andrews & Gary Jules" ~title:"Mad World"
      ~isrc:(isrc_exn "USHM90699796") 190
  in
  expect_winner "etSbOs3aUqI feat repair"
    (R.select_best mad ~excluded_ids:[] ~preferred_isrc:None [ mad_apple ])
    "apple:208118932" Tier_1 AE_primary_artist TE_exact_normalized;

  (* 6. wdHYbyik-p4: The Marvelettes - Please Mr. Postman (Remastered) (149s) *)
  let postman = yt ~artist:"The Marvelettes" ~title:"Please Mr. Postman (Remastered)" 149 in
  let postman_sp =
    cand ~id:"spotify:track:6jX5mso4x00c1EiNMrTU9U" ~artist:"The Marvelettes"
      ~title:"Please Mr. Postman - Single Version / Mono" ~isrc:(isrc_exn "USMO16100266") 148
  in
  Alcotest.(check bool) "Mr. not karaoke" false (L.any_edition (editions postman.title));
  expect_winner "wdHYbyik-p4 Single Version / Mono"
    (R.select_best postman ~excluded_ids:[] ~preferred_isrc:None [ postman_sp ])
    "spotify:track:6jX5mso4x00c1EiNMrTU9U" Tier_1 AE_primary_artist TE_exact_normalized;

  (* 7. sKmGWPb5N3I: Amy Winehouse - Me & Mr Jones (154s) *)
  let amy = yt ~artist:"Amy Winehouse" ~title:"Me & Mr Jones" 154 in
  let amy_apple =
    cand ~id:"apple:1440823840" ~artist:"Amy Winehouse" ~title:"Me & Mr Jones"
      ~isrc:(isrc_exn "GBUM70603492") 153
  in
  Alcotest.(check bool) "Mr without dot not karaoke" false (L.any_edition (editions amy.title));
  expect_winner "sKmGWPb5N3I period-less Mr"
    (R.select_best amy ~excluded_ids:[] ~preferred_isrc:None [ amy_apple ])
    "apple:1440823840" Tier_1 AE_primary_artist TE_exact_normalized;

  (* 8. 7uy0ldI_1HA: Chicago Transit Authority (275s vs Apple 201s rejected) *)
  let chicago =
    yt ~artist:"Chicago Transit Authority"
      ~title:"Does Anybody Really Know What Time It Is?" 275
  in
  let chicago_apple =
    cand ~id:"apple:569212377" ~artist:"Chicago"
      ~title:"Does Anybody Really Know What Time It Is?" 201
  in
  expect_rejected "7uy0ldI_1HA 275s vs 201s"
    (evaluate_candidate chicago ~excluded_ids:[] chicago_apple)
    RR_duration_exceeded

let test_p1_1_cross_script_and_ranking () =
  let same_script_ref =
    yt ~channel:"ThirdPartyChannel" ~artist:"Artist A" ~title:"Blue Sky" 200
  in
  let third_party_cand =
    cand ~id:"apple:tp" ~artist:"ThirdPartyChannel" ~title:"Blue Sky" 200
  in
  expect_rejected "same-script ThirdPartyChannel blocked"
    (evaluate_candidate same_script_ref ~excluded_ids:[] third_party_cand)
    RR_artist_mismatch;

  let cross_ref =
    yt ~channel:"Nerd Connection" ~artist:"\xeb\x84\x88\xeb\x93\x9c\xec\xbb\xa4\xeb\x84\xa5\xec\x85\x98"
      ~title:"\xec\xa2\x8b\xec\x9d\x80 \xeb\xb0\xa4" 200
  in
  let too_long =
    cand ~id:"apple:32s" ~artist:"Nerd Connection"
      ~title:"\xec\xa2\x8b\xec\x9d\x80 \xeb\xb0\xa4" 232
  in
  expect_rejected "cross-script 32s rejected"
    (evaluate_candidate cross_ref ~excluded_ids:[] too_long)
    RR_duration_exceeded;

  let tier2_alias =
    cand ~id:"apple:alias" ~artist:"Nerd Connection"
      ~title:"\xec\xa2\x8b\xec\x9d\x80 \xeb\xb0\xa4" 200
  in
  let tier1_primary =
    cand ~id:"apple:primary" ~artist:"\xeb\x84\x88\xeb\x93\x9c\xec\xbb\xa4\xeb\x84\xa5\xec\x85\x98"
      ~title:"\xec\xa2\x8b\xec\x9d\x80 \xeb\xb0\xa4" 208
  in
  expect_winner "Tier_1 beats Tier_2 alias"
    (R.select_best cross_ref ~excluded_ids:[] ~preferred_isrc:None
       [ tier2_alias; tier1_primary ])
    "apple:primary" Tier_1 AE_primary_artist TE_exact_normalized;

  (* Non-Tier_1 cross-script alias match within 15s rejects as RR_title_mismatch (#236 P3-1). *)
  let live_cross_ref =
    yt ~channel:"Nerd Connection" ~artist:"\xeb\x84\x88\xeb\x93\x9c\xec\xbb\xa4\xeb\x84\xa5\xec\x85\x98"
      ~title:"\xec\xa2\x8b\xec\x9d\x80 \xeb\xb0\xa4 (Live at Hall)" 200
  in
  let live_alias_core =
    cand ~id:"apple:live_alias_core" ~artist:"Nerd Connection"
      ~title:"\xec\xa2\x8b\xec\x9d\x80 \xeb\xb0\xa4 (Live at Club)" 203
  in
  expect_rejected "cross-script alias edition-core within 15s is Title_mismatch"
    (evaluate_candidate live_cross_ref ~excluded_ids:[] live_alias_core)
    RR_title_mismatch;

  (* has_isrc breaks same-tier same-rank tie when preferred_isrc = None (#236 P3-2). *)
  let tie_ref = yt ~artist:"Amy Winehouse" ~title:"Me & Mr Jones" 154 in
  let no_isrc = cand ~id:"apple:a_no_isrc" ~artist:"Amy Winehouse" ~title:"Me & Mr Jones" 154 in
  let with_isrc =
    cand ~id:"apple:z_with_isrc" ~artist:"Amy Winehouse" ~title:"Me & Mr Jones"
      ~isrc:(isrc_exn "GBUM70603492") 156
  in
  expect_winner "has_isrc breaks same-rank tie without preferred_isrc"
    (R.select_best tie_ref ~excluded_ids:[] ~preferred_isrc:None [ no_isrc; with_isrc ])
    "apple:z_with_isrc" Tier_1 AE_primary_artist TE_exact_normalized

let test_p1_2_repair_and_guards () =
  let repaired_ref =
    yt ~channel:"Some Random Channel" ~artist:"\"Mad World\" (feat. Gary Jules)"
      ~title:"Official Music Video" 190
  in
  (match R.derive_search_plan repaired_ref with
   | Error _ -> Alcotest.fail "expected valid plan for feat repair"
   | Ok plan ->
       Alcotest.(check string) "feat_artist beats channel_artist" "Gary Jules" plan.effective_artist);
  List.iter
    (fun bad_channel ->
      let r = yt ~channel:bad_channel ~artist:"\"Track\"" ~title:"Official Audio" 180 in
      match R.derive_search_plan r with
      | Error _ -> Alcotest.fail "expected plan"
      | Ok plan -> Alcotest.(check string) bad_channel "\"Track\"" plan.effective_artist)
    [ "Unknown Artist"; "Spotify"; "SoundCloud" ];
  List.iter
    (fun (a, b, want) ->
      Alcotest.(check bool) (a ^ " | " ^ b) want (L.editions_compatible (editions a) (editions b));
      Alcotest.(check bool) (b ^ " | " ^ a) want (L.editions_compatible (editions b) (editions a)))
    [ ("Song (Live - Unplugged)", "Song (Live Unplugged Acoustic)", true);
      ("Song (Live)", "Song (Live Acoustic)", true);
      ("Song (Live)", "Song (Unplugged)", true);
      ("Song (Live Acoustic)", "Song (Unplugged)", true);
      ("Song (Live)", "Song", false);
      ("Song (Unplugged)", "Song", false);
      ("Song (Live)", "Song (Acoustic)", false);
      ("Song (Live Remix)", "Song (Live)", false);
      ("Song (Live Cover)", "Song (Live)", false) ];
  Alcotest.(check bool)
    "MR suffix still flags karaoke"
    true
    (editions "Song (MR)").ef_karaoke;
  let deriv_ref = yt ~artist:"Singer" ~title:"Hit Song (Cover)" 200 in
  expect_rejected "derivative-only rejected"
    (evaluate_candidate deriv_ref ~excluded_ids:[]
       (cand ~id:"apple:1" ~artist:"Singer" ~title:"Hit Song (Cover)" 200))
    RR_derivative_only_reference

let test_adversarial_brackets () =
  let payload = String.make 10_000 '(' ^ "a" in
  Alcotest.(check (list string)) "10k parens terminates cleanly" [ "a" ] (L.title_key R.normal (R.text payload))

let test_isrc_mismatch_and_exclusions () =
  let r_isrc = isrc_exn "USRC18904293" in
  let c_isrc = isrc_exn "DEXO12685184" in
  let ref_t = { (yt ~artist:"A" ~title:"T" 180) with source = Spotify; isrc = Some r_isrc } in
  expect_rejected "isrc mismatch"
    (evaluate_candidate ref_t ~excluded_ids:[] (cand ~id:"c1" ~artist:"A" ~title:"T" ~isrc:c_isrc 180))
    RR_isrc_mismatch;
  expect_rejected "isrc match duration exceeded"
    (evaluate_candidate ref_t ~excluded_ids:[] (cand ~id:"c2" ~artist:"A" ~title:"T" ~isrc:r_isrc 200))
    RR_duration_exceeded;
  expect_rejected "excluded candidate"
    (evaluate_candidate ref_t ~excluded_ids:[ "c3" ] (cand ~id:"c3" ~artist:"A" ~title:"T" 180))
    RR_excluded_candidate;
  expect_rejected "not playable"
    (evaluate_candidate ref_t ~excluded_ids:[] (cand ~id:"c4" ~playable:false ~artist:"A" ~title:"T" 180))
    RR_not_playable

let test_apple_and_spotify_catalog_plan () =
  List.iter
    (fun source ->
      let ref_t =
        {
          (yt ~artist:"IU (아이유)" ~title:"Palette (feat. G-DRAGON)" 217) with
          source;
          channel = None;
        }
      in
      match R.derive_search_plan ref_t with
      | Error _ -> Alcotest.fail "expected valid catalog plan for streaming seed"
      | Ok plan ->
          Alcotest.(check bool)
            "primary query has no YouTube Topic suffix"
            true
            (match plan.queries with
             | q :: _ ->
                 String.equal q "IU (아이유) Palette (feat. G-DRAGON)"
                 && not (String.ends_with ~suffix:" Topic" q)
             | [] -> false);
          Alcotest.(check bool)
            "no query appends Topic"
            true
            (List.for_all (fun q -> not (String.ends_with ~suffix:" Topic" q)) plan.queries);
          Alcotest.(check (option string))
            "us_bridge_query populated for storefront ISRC bridge"
            (Some "아이유 Palette")
            plan.us_bridge_query)
    [ R.Apple_music; R.Spotify ]

(* Titles and credits heard on the air, with the answer each needs. *)
let test_same_recording_cases () =
  let judge ?channel ?isrc ?cand_isrc (artist, title, seconds) (cand_artist, cand_title, cand_seconds) =
    match
      evaluate_candidate (yt ?channel ?isrc ~artist ~title seconds) ~excluded_ids:[]
        (cand ?isrc:cand_isrc ~id:"apple:1" ~artist:cand_artist ~title:cand_title cand_seconds)
    with
    | R.Accepted _ -> true
    | R.Rejected _ -> false
  in
  let check want reference candidate got =
    let (artist, title, _), (cand_artist, cand_title, _) = reference, candidate in
    Alcotest.(check bool) (String.concat " | " [ artist; title; cand_artist; cand_title ]) want got
  in
  let same reference candidate = check true reference candidate (judge reference candidate) in
  let other reference candidate = check false reference candidate (judge reference candidate) in
  same ("IU", "Palette", 217) ("IU", "Palette (Official Audio)", 218);
  List.iter
    (fun title -> other ("IU", "Palette", 217) ("IU", title, 217))
    [ "Palette (Live)"; "Palette (라이브)"; "Palette (Cover)"; "Palette (커버)"; "Palette (Karaoke)";
      "Palette (노래방)"; "Palette (Remix)"; "Palette (Acoustic)"; "Palette (Instrumental)"; "Palette (Inst.)";
      "Palette (Sped Up)"; "(MR)"; "[MR]"; "{MR}"; "Palette (MR)"; "Palette [MR]"; "Palette {MR}"; "Palette MR";
      "Palette - MR"; "Palette (MR Version)"; "Palette (MR Ver.)"; "Palette (Live MR)"; "Palette (mr/inst)";
      "Palette (MR 반주)"; "Palette (MR제거)"; "Palette MR 제거"; "Palette MR 포함" ];
  List.iter
    (fun title -> same ("Artist", title, 210) ("Artist", title, 210))
    [ "Me & Mr Jones"; "Amy Winehouse - Me & Mr Jones"; "AMY WINEHOUSE - ME & MR JONES"; "Mr Jones"; "Mr Blue Sky";
      "Mr. Brightside"; "Mr. Tambourine Man"; "MR. BIG" ];
  other ("Artist", "A B", 200) ("Artist", "AB", 200);
  same ("Slowdive Official", "Sugar For The Pill", 271) ("Slowdive", "Sugar for the Pill", 271);
  same ("이지금 [IU Official]", "Palette", 217) ("IU", "Palette", 217);
  other ("Artist [Official]", "Song", 200) ("Official", "Song", 200);
  same ("Nirvana", "The Man Who Sold The World (MTV Unplugged)", 218)
    ("Nirvana", "The Man Who Sold the World (Live Acoustic)", 261);
  same ("Shigeru Umebayashi", "Yumeji's Theme (화양연화)", 142)
    ("Shigeru Umebayashi", "Yumeji's Theme - Theme from 'In the Mood for Love'", 145);
  same ("Nile Rodgers & CHIC", "Good Times (Original 12\" Mix)", 487) ("CHIC", "Good Times", 495);
  same ("이지금 [IU Official]", "Meaning of you (너의 의미 (feat. 김창완))", 195) ("IU", "너의 의미 (feat. 김창완)", 195);
  same ("Singer", "Song (너의 의미 (feat. A (B)))", 200) ("Singer", "너의 의미", 200);
  (* A title that is only close to the song's needs a length within five seconds. *)
  same ("Singer", "Song (노래)", 200) ("Singer", "Song", 205);
  other ("Singer", "Song (노래)", 200) ("Singer", "Song", 206);
  (* A YouTube upload may name the song first. A Topic channel never does. *)
  let reversed = ("Space Song", "Beach House (OFFICIAL AUDIO)", 321) and song = ("Beach House", "Space Song", 321) in
  check true reversed song (judge ~channel:"IndieVault" reversed song);
  check false reversed song (judge ~channel:"Space Song - Topic" reversed song);
  let isrc = isrc_exn "USRIGHT00001" and cand_isrc = isrc_exn "USWRONG00001" in
  check false reversed song (judge ~channel:"IndieVault" ~isrc ~cand_isrc reversed song)

(* Which video plays an Apple Music or Spotify song. *)
let test_video_for_a_catalogue_song () =
  let song : R.reference_track =
    { source = Apple_music; artist = "IU"; title = "Palette"; channel = None; duration_s = 217; isrc = None }
  in
  let video ?(title = "Palette") ?raw_title ?channel id duration_s =
    cand ?raw_title ?channel ~id ~artist:"IU" ~title duration_s
  in
  let pick label want videos =
    let got = (R.select_best song ~excluded_ids:[] ~preferred_isrc:None videos).winner in
    Alcotest.(check (option string)) label want (Option.map (fun (m : R.match_record) -> m.candidate_id) got)
  in
  let topic = video ~channel:"IU - Topic" "video:topic" 220 in
  let own = video ~channel:"IU" "video:own" 218 in
  let fan = video ~channel:"Fan Uploads" "video:fan" 217 in
  pick "the Topic channel's video plays the recording itself" (Some "video:topic") [ fan; own; topic ];
  pick "then the artist's own channel" (Some "video:own") [ fan; own ];
  pick "any channel will do" (Some "video:fan") [ fan ];
  pick "a better title goes before the channel" (Some "video:fan")
    [ video ~title:"Palette (2017)" ~channel:"IU - Topic" "video:topic" 217; fan ];
  pick "the full title says that a video is live" None
    [ video ~raw_title:"IU - Palette (Live)" ~channel:"IU" "video:live" 217 ];
  let bilingual : R.reference_track = { song with title = "너의 의미"; duration_s = 193 } in
  let inner = video ~title:"Meaning of you" ~raw_title:"Meaning of you (너의 의미)" "video:inner" 193 in
  Alcotest.(check bool) "the full title holds the song's own name" true
    (Option.is_some (R.select_best bilingual ~excluded_ids:[] ~preferred_isrc:None [ inner ]).winner)

(* Apple Music and Spotify each answered for one 200 second track. *)
let test_two_services_with_different_codes () =
  let one = isrc_exn "USAAA2600001" and other = isrc_exn "USBBB2600002" in
  let apple ?isrc ?(title = "Song") duration_s = cand ?isrc ~id:"apple:1" ~artist:"Artist" ~title duration_s in
  let spotify ?isrc ?(title = "Song") duration_s =
    cand ?isrc ~id:"spotify:track:1" ~artist:"Artist" ~title duration_s
  in
  let check label want first second =
    Alcotest.(check string) label want (R.pair_choice_name (R.settle_pair ~duration_s:200 first second))
  in
  check "one code, however long" "both" (apple ~isrc:one 200) (spotify ~isrc:one 214);
  check "one of them has no code" "both" (apple ~isrc:one 200) (spotify 214);
  check "a reissue" "both" (apple ~isrc:one 200) (spotify ~isrc:other 205);
  check "another length" "first" (apple ~isrc:one 200) (spotify ~isrc:other 206);
  check "another length, the second is closer" "second" (apple ~isrc:one 190) (spotify ~isrc:other 199);
  check "equally far" "first" (apple ~isrc:one 190) (spotify ~isrc:other 210);
  check "a live recording" "first" (apple ~isrc:one 200) (spotify ~isrc:other ~title:"Song (Live)" 200);
  check "two live recordings" "both" (apple ~isrc:one ~title:"Song (Live)" 200)
    (spotify ~isrc:other ~title:"Song (Live Acoustic)" 201)

let test_split_artist_tokens () =
  List.iter
    (fun (artist, want) -> Alcotest.(check (list string)) artist want (split_artist_tokens artist))
    [ ( "Nile Rodgers x CHIC & Friends, Foo / Bar feat. Baz ft. Qux",
        [ "Nile Rodgers"; "CHIC"; "Friends"; "Foo"; "Bar"; "Baz"; "Qux" ] );
      ("Malcolm X", [ "Malcolm X" ]);
      ("X Ambassadors", [ "X Ambassadors" ]) ]

let test_strip_leading_artist () =
  List.iter
    (fun (artist, title, want) -> Alcotest.(check string) title want (strip_leading_artist ~artist title))
    [ ("Henry Mancini", "Henry Mancini \"Moon River\" (Official Visualizer)", "Moon River");
      ("Henry Mancini", "Henry Mancini \"Moon River\" (Live)", "Moon River (Live)");
      ("Henry Mancini", "Henry Mancini 'Don't'", "Don't");
      ("Henry Mancini", "Henry Mancini 'Don't' (Official Audio)", "Don't");
      ("Henry Mancini", "Henry Mancini 'Don't", "'Don't");
      ("Bad Company", "Bad Company", "Bad Company");
      ("Bad Company", "Bad Company (Official Audio)", "Bad Company (Official Audio)");
      ("옥상달빛 / Okdal", "옥상달빛 OKDAL 「수고했어, 오늘도」", "수고했어, 오늘도");
      ("옥상달빛 / Okdal", "옥상달빛 / OKDAL 「수고했어, 오늘도」", "수고했어, 오늘도");
      ("옥상달빛 / Okdal", "옥상달빛/OKDAL『수고했어, 오늘도』", "수고했어, 오늘도");
      ("옥상달빛 / Okdal", "옥상달빛 - OKDAL 『수고했어, 오늘도』 (Official Video)", "수고했어, 오늘도");
      ("옥상달빛 / Okdal", "옥상달빛 OKDAL - (Official Audio)", "옥상달빛 OKDAL - (Official Audio)");
      ("Okdal / 옥상달빛", "Okdal / 옥상달빛", "Okdal / 옥상달빛");
      ("Okdal", "Okdal-ish Song", "Okdal-ish Song");
      ("Foo Bar", "Foo Bar - ...", "Foo Bar - ...") ]

let test_topic_suffix_preserves_selection () =
  List.iter
    (fun (channel, expected) ->
      let reference = yt ~channel ~artist:"IU" ~title:"Palette" 218 in
      let candidates =
        [ cand ~id:"apple:1" ~artist:"IU" ~title:"Palette" ~raw_title:"IU - Palette"
            ~channel ~isrc:(isrc_exn "USRC12345678") 218
        ; cand ~id:"spotify:1" ~artist:"Other" ~title:"Palette"
            ~channel ~isrc:(isrc_exn "KRA381700002") 219
        ]
      in
      let result = R.select_best reference ~excluded_ids:[] ~preferred_isrc:None candidates in
      Alcotest.(check (option string)) (Printf.sprintf "winner for %S" channel)
        (Some expected) (Option.map (fun (winner : R.match_record) -> winner.candidate_id) result.winner))
    [ "Other - Topic", "spotify:1"
    ; "Other  - Topic", "spotify:1"
    ; "Other\194\160- Topic", "apple:1"
    ; "Other  -  Topic", "apple:1"
    ]

(* The artist and the song in a YouTube upload's title and channel. *)
let test_split_upload () =
  let mad = "\"Mad World\" (feat. Gary Jules) - Official Music Video" in
  List.iter
    (fun (title, uploader, want) ->
      Alcotest.(check (pair string string)) (title ^ " | " ^ uploader) want (R.split_upload ~title ~uploader))
    [ ("IU - Palette", "Fan Uploads", ("IU", "Palette"));
      ("IU | Palette - Live", "Fan Uploads", ("IU | Palette", "Live"));
      ("IU | Palette", "Fan Uploads", ("IU", "Palette"));
      ("Palette", "IU - Topic", ("IU", "Palette"));
      ("Palette", "IU Official", ("IU Official", "Palette"));
      (* Only YouTube's own ending is taken off a channel. *)
      ("Palette", "IU\194\160- Topic", ("IU\194\160- Topic", "Palette"));
      ("Palette", "IU - Topics", ("IU - Topics", "Palette"));
      (* Any blank parts, and two labels in a row are only labels. *)
      ("IU\194\160- Palette", "Fan Uploads", ("IU", "Palette"));
      ("Beach \226\128\148 2011 Remaster [M/V]", "Some Band VEVO", ("Some Band", "Beach"));
      ("IU-Palette -", "", ("", "IU-Palette -"));
      ("The Beatles - From Me to You", "ClassicRock", ("The Beatles", "From Me to You"));
      (* The title only says what the video is: the song stands before it. *)
      (mad, "Gary Jules Official", ("Gary Jules", "Mad World (feat. Gary Jules)"));
      (mad, "Some Random Channel", ("Gary Jules", "Mad World (feat. Gary Jules)"));
      (mad, "", ("Gary Jules", "Mad World (feat. Gary Jules)"));
      ("Some Song - Official Music Video", "Some Band VEVO", ("Some Band", "Some Song"));
      ("Some Song - Official Music Video", "", ("Some Song", "Official Music Video"));
      ("Some Song - Remastered", "Spotify", ("Some Song", "Remastered")) ]

let test_untagged_title () =
  List.iter
    (fun (title, want) -> Alcotest.(check string) title want (R.untagged_title title))
    [ ("밤편지 (가사)", "밤편지");
      ("[Official Video] Song (Official Audio)", "Song");
      ("Song (Lyrics English / 한국어)", "Song");
      ("Song [한글 자막] ", "Song");
      ("Song (Official Lyrics) subtitulado español", "Song");
      ("Song (feat. IU) [M/V]", "Song (feat. IU)");
      ("Song (Live)", "Song (Live)");
      ("Song (Official Video) (2011 Remaster)", "Song (Official Video) (2011 Remaster)");
      ("Song (Unofficial Video)", "Song (Unofficial Video)");
      (* Nothing would be left of these. *)
      ("(가사)", "(가사)");
      ("[MV] (가사)", "[MV] (가사)") ]

let () =
  Alcotest.run "radio_recording"
    [
      ( "authority",
        [
          Alcotest.test_case "smart constructors" `Quick test_smart_constructors;
          Alcotest.test_case "Topic suffix preserves selection" `Quick test_topic_suffix_preserves_selection;
          Alcotest.test_case "eight real radio24 tracks" `Quick test_eight_radio24_tracks;
          Alcotest.test_case "P1-1 cross-script and ranking" `Quick test_p1_1_cross_script_and_ranking;
          Alcotest.test_case "P1-2 repair and guards" `Quick test_p1_2_repair_and_guards;
          Alcotest.test_case "adversarial brackets" `Quick test_adversarial_brackets;
          Alcotest.test_case "isrc mismatch and exclusions" `Quick test_isrc_mismatch_and_exclusions;
          Alcotest.test_case "apple and spotify catalog plans" `Quick test_apple_and_spotify_catalog_plan;
          Alcotest.test_case "same recording or another one" `Quick test_same_recording_cases;
          Alcotest.test_case "a video for a catalogue song" `Quick test_video_for_a_catalogue_song;
          Alcotest.test_case "two services with different codes" `Quick test_two_services_with_different_codes;
          Alcotest.test_case "artists joined in one credit" `Quick test_split_artist_tokens;
          Alcotest.test_case "a title that starts with its artist" `Quick test_strip_leading_artist;
          Alcotest.test_case "an upload's artist and song" `Quick test_split_upload;
          Alcotest.test_case "a title without its upload's tags" `Quick test_untagged_title;
        ] );
    ]
