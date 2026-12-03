(* The event-stream rules Sse follows (WHATWG), case by case, as
   apps/apple/MascClient/Tests/ServerSentEventsTests.swift checks them. *)

open Masc_desktop_chat

let event =
  Alcotest.testable
    (fun ppf (e : Sse.event) ->
      Format.fprintf ppf "{name=%a; data=%S; id=%a}"
        (Format.pp_print_option Format.pp_print_string)
        e.name e.data
        (Format.pp_print_option Format.pp_print_string)
        e.id)
    ( = )

let events = Alcotest.list event
let parse bytes = Sse.feed (Sse.create ()) bytes
let data ?name ?id data : Sse.event = { name; data; id }

let line_ends () =
  Alcotest.check events "LF, CRLF and CR end lines alike"
    [ data "a"; data "b"; data "c" ]
    (parse "data: a\n\ndata: b\r\n\r\ndata: c\r\r");
  Alcotest.check events "a CRLF between data lines ends one line, not two"
    [ data "a\nb" ]
    (parse "data: a\r\ndata: b\r\n\r\n")

let crlf_split_across_feeds () =
  let parser = Sse.create () in
  let first = Sse.feed parser "data: a\r" in
  let second = Sse.feed parser "\ndata: b\r\n\r\n" in
  Alcotest.check events "no event before the blank line" [] first;
  Alcotest.check events "an LF after the last feed's CR ends no second line"
    [ data "a\nb" ] second

let data_lines_join () =
  Alcotest.check events "data lines join with LF, one space dropped"
    [ data "one\n two\n" ]
    (parse "data:one\ndata:  two\ndata\n\n")

let comments_and_unknown_fields () =
  Alcotest.check events "comments, retry and other fields are skipped"
    [ data "x" ]
    (parse ": keep-alive\nretry: 10\nfoo: bar\ndata: x\n\n")

let no_data_no_event () =
  Alcotest.check events "an event without data is not sent" []
    (parse "event: ping\nid: 4:0\n\n")

let id_does_not_carry_over () =
  Alcotest.check events "each event has only its own id"
    [ data ~id:"0:0" ~name:"m" "a"; data "b" ]
    (parse "event: m\nid: 0:0\ndata: a\n\ndata: b\n\n")

let id_with_nul_is_ignored () =
  Alcotest.check events "an id with NUL is not taken" [ data "a" ]
    (parse "id: 1\0002\ndata: a\n\n")

let byte_order_mark () =
  Alcotest.check events "one BOM at the start is skipped" [ data "a" ]
    (parse "\xEF\xBB\xBFdata: a\n\n");
  Alcotest.check events "a BOM later is part of the line" []
    (parse "\n\xEF\xBB\xBFdata: a\n\n")

let unfinished_event_stays () =
  let parser = Sse.create () in
  Alcotest.check events "no event before the blank line" []
    (Sse.feed parser "data: a\n");
  Alcotest.check events "the next feed finishes it" [ data "a" ]
    (Sse.feed parser "\n")

let () =
  Alcotest.run "sse"
    [
      ( "rules",
        [
          Alcotest.test_case "line ends" `Quick line_ends;
          Alcotest.test_case "CRLF across feeds" `Quick crlf_split_across_feeds;
          Alcotest.test_case "data lines" `Quick data_lines_join;
          Alcotest.test_case "comments and fields" `Quick
            comments_and_unknown_fields;
          Alcotest.test_case "no data" `Quick no_data_no_event;
          Alcotest.test_case "id per event" `Quick id_does_not_carry_over;
          Alcotest.test_case "id with NUL" `Quick id_with_nul_is_ignored;
          Alcotest.test_case "byte order mark" `Quick byte_order_mark;
          Alcotest.test_case "unfinished event" `Quick unfinished_event_stays;
        ] );
    ]
