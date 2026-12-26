(* alphaTex text to beats on their counts, or to why it is not a score. The
   counts are in ticks: a quarter note is 96. *)

open Alcotest
open Masc_tui_ui

let failure =
  testable
    (fun ppf failure -> Format.pp_print_string ppf (Alphatex_failure.to_text failure))
    ( = )

let read text =
  match Alphatex_score.read text with
  | Ok score -> score
  | Error reason -> failf "%S is refused: %s" text (Alphatex_failure.to_text reason)

(* Each beat of each measure: its start, its span and the frets it sounds. *)
let beats text =
  let fret (note : Alphatex_note.t) =
    let tie = match note.attack with Tied -> "~" | Struck | Muted -> "" in
    Printf.sprintf "%s%s.%d" tie note.fret note.on_string
  in
  let beat (beat : Alphatex_bars.beat) =
    ((beat.start, beat.span), List.map fret beat.notes)
  in
  List.map
    (fun (measure : Alphatex_bars.measure) -> List.map beat measure.beats)
    (read text).measures

let check_beats label expected text =
  check (list (list (pair (pair int int) (list string)))) label expected (beats text)

let test_counts () =
  check_beats "a length holds until another is said, in the next bar too"
    [ [ ((0, 48), [ "3.3" ]); ((48, 48), []); ((96, 192), [ "0.1"; "x.2" ]) ]
    ; [ ((0, 192), [ "5.3" ]); ((192, 96), []) ]
    ]
    ":8 3.3 r (0.1 x.2).2 | 5.3 r.4";
  check_beats "markup changes the length of its own beat"
    [ [ ((0, 144), [ "3.3" ])
      ; ((144, 168), [ "3.3" ])
      ; ((312, 64), [ "3.3" ])
      ; ((376, 0), [ "3.3" ])
      ; ((376, 96), [ "3.3" ])
      ]
    ]
    "3.3{d} 3.3 {dd} 3.3{tu 3} 3.3{gr} 3.3";
  check_beats "a length after the effects belongs to the beat before it"
    [ [ ((0, 48), [ "19.2" ]); ((48, 48), [ "5.2" ]) ] ]
    "19.2{v f}.8 5.2"

let test_bars () =
  let edges text =
    List.map
      (fun (measure : Alphatex_bars.measure) ->
        ( (List.length measure.beats, measure.repeat_start)
        , (measure.repeat_end, measure.endings) ))
      (read text).measures
  in
  check
    (list (pair (pair int bool) (pair (option int) (list int))))
    "a directive after a beat starts the bar it belongs to"
    [ ((1, false), (None, []))
    ; ((2, true), (None, []))
    ; ((1, false), (Some 2, [ 1; 3 ]))
    ]
    (edges "3.3 \\ro 3.3 3.3 \\rc 2 \\ae (3 1) 3.3");
  let measures label expected text =
    check int label expected (List.length (read text).measures)
  in
  measures "empty bars at the end are dropped" 1 "3.3 | | |";
  measures "an empty bar between two others is kept" 3 "3.3 | | 3.3";
  measures "an empty last bar with a section is kept" 2 "3.3 | \\section \"B\" |";
  measures "a time signature said again changes nothing" 1 "3.3 | \\ts 4 4 |";
  measures "another time signature does" 2 "3.3 | \\ts 3 4 |"

let test_ties () =
  check_beats "a tie holds the fret from three bars before"
    [ [ ((0, 96), [ "7.3" ]) ]; []; []; [ ((0, 96), []); ((96, 96), [ "~7.3" ]) ] ]
    "7.3 | | | r -.3"

let test_part () =
  let score =
    read
      "\\track \"Lead\" \"L\" {instrument 30} \\staff {tabs /* only */} \\tuning (E4 Bb3 G3) 2.3"
  in
  check (list string) "the tuning names the lines" [ "E"; "Bb"; "G" ] score.tuning

let test_refusals () =
  let refuses text expected =
    match Alphatex_score.read text with
    | Ok _ -> failf "%S is read as a score" text
    | Error reason -> check failure text expected reason
  in
  let missing directive argument =
    Alphatex_failure.Missing_argument { directive; argument }
  in
  refuses "\\capo \"2\" 3.3" (missing "capo" Number);
  refuses "\\words 3.3" (missing "words" Quoted_text);
  refuses "\\Tempo fast 3.3" (missing "Tempo" Number);
  refuses "\\ae 3.3" (missing "ae" Numbers);
  refuses "\\bend 3.3" (Unknown_directive "bend");
  refuses "\\title \"only\"" No_music;
  refuses "3.3 \\tuning E4 B3" Tuning_after_music;
  refuses "\\tuning E4 B3 \\tuning E4 B3 3.1" Second_tuning;
  refuses "\\instrument piano 3.3" (Unsupported_instrument "piano");
  refuses "\\instrument 25 3.3" Instrument_without_tuning;
  refuses "\\rc 0 3.3" (Repeat_count_out_of_range "0");
  refuses "\\ae (1 32) 3.3" (Alternate_ending_out_of_range "1 32");
  refuses "3.3.5" (Duration_outside_subset ".5");
  refuses "123.1" (Fret_out_of_range "123");
  refuses "3.7" (String_past_tuning { string = 7; strings = 6 });
  refuses "(3.3 5.3)" (Chord_string_twice 3);
  refuses "(3.3 {d} 5.2)" (Unsupported_rhythm "d");
  refuses "3.3{tu 5}" (Unsupported_rhythm "tu 5");
  refuses "{v} 3.3" Effect_without_note;
  refuses "7.3 | | | | -.3" (Tie_without_note 3);
  refuses "x.3 -.3" (Tie_to_dead_note 3);
  refuses "(3.3 5.2" (Unclosed Chord);
  refuses "3.3 /* and then" (Unclosed Comment)

let test_rhythm_line () =
  let letters text =
    match Alphatex.render_tab ~rhythm:true ~max_width:80 text with
    | Error reason -> failf "%S is not drawn: %s" text (Alphatex.failure_text reason)
    | Ok lines ->
        List.nth lines (List.length lines - 1)
        |> String.to_seq
        |> Seq.filter (function 'a' .. 'z' -> true | _ -> false)
        |> String.of_seq
  in
  check string "only a beat of a plain length has a letter" "qe"
    (letters "3.3 3.3{d} 3.3{dd} 3.3.8 3.3{tu 3}")

let () =
  run "alphatex"
    [ ( "score"
      , [ test_case "beats stand on their counts" `Quick test_counts
        ; test_case "bars open and close" `Quick test_bars
        ; test_case "ties hold an earlier note" `Quick test_ties
        ; test_case "the part is described before it plays" `Quick test_part
        ; test_case "refusals say what is wrong" `Quick test_refusals
        ] )
    ; ("tab", [ test_case "the rhythm line" `Quick test_rhythm_line ])
    ]
