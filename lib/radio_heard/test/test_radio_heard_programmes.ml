(* What the operator may write in heard-programmes.toml. *)

module Hints = Voice_transcription_hints
module Programmes = Radio_heard.Programmes

let podcast =
  [ "id", {|"morning-news"|}; "kind", {|"podcast"|}; "title", {|"Morning News"|}; "publisher", {|"Example Radio"|};
    "page", {|"https://example.org/news"|}; "url", {|"https://example.org/feed.xml"|} ]

(* [changes] take the place of the lines with the same key. *)
let programme changes =
  let left = List.filter (fun (key, _) -> not (List.mem_assoc key changes)) podcast in
  String.concat "\n" ("[[programme]]" :: List.map (fun (key, value) -> key ^ " = " ^ value) (left @ changes)) ^ "\n"

let read text = match Programmes.of_text text with
  | Ok settings -> settings
  | Error reason -> Alcotest.fail reason

let refused what text = match Programmes.of_text text with
  | Ok _ -> Alcotest.failf "%s is accepted" what
  | Error _ -> ()

let test_a_podcast () =
  let settings =
    read ("keep_hours = 24\n"
          ^ programme [ "languages", {|["en", "ko"]|}; "names", {|["Kim Example"]|}; "minutes", "5" ]) in
  Alcotest.(check int) "kept" 24 settings.keep_hours;
  match settings.programmes with
  | [ heard ] ->
    Alcotest.(check string) "feed" "https://example.org/feed.xml" heard.feed;
    Alcotest.(check int) "minutes" 5 heard.minutes;
    Alcotest.(check (list string)) "languages" [ "en"; "ko" ] (Hints.languages heard.hints);
    Alcotest.(check (list string)) "names" [ "Kim Example" ] (Hints.names heard.hints)
  | [] | _ :: _ -> Alcotest.fail "one programme was expected"

let test_who_is_chosen () =
  let evening = [ "id", {|"evening-news"|}; "url", {|"https://example.org/evening.xml"|} ] in
  let settings = read (programme [] ^ programme evening) in
  let is_chosen expected id = Alcotest.(check bool) id expected (Programmes.chosen settings id) in
  is_chosen true "morning-news";
  is_chosen true "evening-news";
  is_chosen false "night-news"

let test_a_station_without_the_file () =
  let folder = Filename.temp_dir "heard" "" in
  Fun.protect ~finally:(fun () -> Sys.rmdir folder) (fun () ->
    match Programmes.read folder with
    | Ok { programmes = []; _ } -> ()
    | Ok { programmes = _ :: _; _ } -> Alcotest.fail "nobody chose a programme"
    | Error reason -> Alcotest.fail reason)

let test_refusals () =
  refused "a transcript of three days" "keep_hours = 72\n";
  refused "a kind that nobody can hear yet" (programme [ "kind", {|"live"|} ]);
  refused "a key that nothing reads" (programme [ "channels", {|["main"]|} ]);
  refused "a feed that is not https" (programme [ "url", {|"http://example.org/feed.xml"|} ]);
  refused "a name that OpenAI refuses" (programme [ "names", {|["<b>"]|} ]);
  refused "an hour" (programme [ "minutes", "60" ]);
  refused "no publisher" (programme [ "publisher", {|""|} ]);
  refused "the same id twice" (programme [] ^ programme [ "url", {|"https://example.org/another.xml"|} ]);
  refused "the same feed twice" (programme [] ^ programme [ "id", {|"evening-news"|} ])

let () =
  let case name act = Alcotest.test_case name `Quick act in
  Alcotest.run "radio heard programmes"
    [ ( "heard-programmes.toml",
        [ case "a podcast" test_a_podcast;
          case "who is chosen" test_who_is_chosen;
          case "a station without the file" test_a_station_without_the_file;
          case "refusals" test_refusals ] ) ]
