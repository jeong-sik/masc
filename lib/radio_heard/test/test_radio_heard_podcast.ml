(* Which episode of a feed is heard. *)

module Podcast = Radio_heard.Podcast

let item ?(guid = "") ?(date = "") ?(sound = "https://cdn.example.org/a.mp3") title =
  let field name = function "" -> "" | text -> Printf.sprintf "<%s>%s</%s>" name text name in
  Printf.sprintf "<item><title>%s</title>%s%s<enclosure url=\"%s\" length=\"1\" type=\"audio/mpeg\"/></item>" title
    (field "guid" guid) (field "pubDate" date) sound

let feed items =
  "\xEF\xBB\xBF<?xml version=\"1.0\" encoding=\"UTF-8\"?>\
   <rss version=\"2.0\" xmlns:itunes=\"http://www.itunes.com/dtds/podcast-1.0.dtd\"><channel><title>Example</title>"
  ^ String.concat "" items ^ "</channel></rss>"

let noon = 1_797_940_800 (* 22 December 2026, UTC. *)
let newest items = Podcast.newest ~now:noon (feed items)

let is_guid expected items = match newest items with
  | Ok episode -> Alcotest.(check string) "the episode" expected episode.guid
  | Error reason -> Alcotest.fail reason

let refused what items = Alcotest.(check bool) what true (Result.is_error (newest items))
let monday = "Mon, 21 Dec 2026 06:00:00 -0500"
let tuesday = "Tue, 22 Dec 2026 06:00:00 -0500"

let test_the_latest_date () =
  (* Some feeds begin with the oldest, and some pin a trailer to the top. *)
  is_guid "new" [ item ~guid:"old" ~date:monday "Old"; item ~guid:"new" ~date:tuesday "New" ];
  is_guid "new"
    [ item ~guid:"pinned" "Trailer"; item ~guid:"new" ~date:tuesday "New"; item ~guid:"old" ~date:monday "Old" ];
  is_guid "first" [ item ~guid:"first" "One"; item ~guid:"second" "Two" ];
  (* As Megaphone writes them. *)
  is_guid "new" [ item ~guid:"old" ~date:monday "Old"; item ~guid:"new" ~date:"Tue, 22 Dec 2026 11:00:00 -0000" "New" ];
  (* Announced ahead, or a year that was mistyped. *)
  is_guid "new" [ item ~guid:"next" ~date:"Tue, 22 Dec 2026 12:00:01 GMT" "Next"; item ~guid:"new" ~date:tuesday "New" ]

let test_what_an_episode_says () =
  let sound = "https://cdn.example.org/a.mp3?x=1&amp;y=2" in
  match newest [ item ~guid:" guid-1 " ~date:tuesday ~sound "<![CDATA[Rain & wind]]>" ] with
  | Error reason -> Alcotest.fail reason
  | Ok episode ->
    Alcotest.(check string) "guid" "guid-1" episode.guid;
    Alcotest.(check (option string)) "title" (Some "Rain & wind") episode.title;
    Alcotest.(check string) "sound" "https://cdn.example.org/a.mp3?x=1&y=2" episode.sound;
    Alcotest.(check (option int)) "date" (Some 1_797_937_200) episode.aired_at

let test_an_older_one_does_not_stand_in () =
  let old = item ~guid:"old" ~date:monday "Old" in
  refused "no guid" [ item ~date:tuesday "New"; old ];
  refused "http" [ item ~guid:"new" ~date:tuesday ~sound:"http://cdn.example.org/a.mp3" "New"; old ];
  refused "a name in the address" [ item ~guid:"new" ~date:tuesday ~sound:"https://a:b@example.org/a.mp3" "New"; old ];
  refused "a date that cannot be read" [ item ~guid:"new" ~date:"Tue, 22 Dec 2026 06:00:00 BST" "New"; old ];
  refused "nothing is out" [ item ~guid:"next" ~date:"Wed, 23 Dec 2026 06:00:00 GMT" "Next" ];
  refused "no episode" []

(* The parser takes the square of the attributes of an element, and of the
   elements around it that name a namespace. *)
let test_a_feed_the_parser_would_not_finish () =
  let times count text = String.concat "" (List.init count text) in
  let beside extra = [ item ~guid:"new" ~date:tuesday "New" ^ extra ] in
  let attributes count = "<note" ^ times count (Printf.sprintf " a%d=\"=>\"") ^ "/>" in
  is_guid "new" (beside (attributes 100));
  refused "101 attributes" (beside (attributes 101));
  refused "32,000 attributes" (beside (attributes 32_000));
  (* rss and channel are around them. *)
  let inside count =
    times count (Printf.sprintf "<b xmlns:n%d=\"urn:n\">") ^ times count (fun (_ : int) -> "</b>") in
  is_guid "new" (beside (inside 98));
  refused "101 levels" (beside (inside 99));
  refused "200,000 levels" (beside (inside 200_000));
  is_guid "new" (beside ("<!-- " ^ String.make 200 '=' ^ " --><![CDATA[" ^ String.make 200 '=' ^ "]]>"))

let () =
  let case name act = Alcotest.test_case name `Quick act in
  Alcotest.run "radio heard podcast"
    [ ( "the newest episode",
        [ case "the latest date" test_the_latest_date;
          case "what it says" test_what_an_episode_says;
          case "an older one does not stand in" test_an_older_one_does_not_stand_in;
          case "of a feed the parser would not finish" test_a_feed_the_parser_would_not_finish ] ) ]
