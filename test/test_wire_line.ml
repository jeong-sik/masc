open Alcotest

type ending =
  | End_of_input
  | Too_long

(* Every line of [text] by [line], and how the reading ended. The text arrives
   [piece] bytes at a time. *)
let read line ~piece ~max_size text =
  let rec pieces at =
    if at >= String.length text
    then []
    else (
      let length = min piece (String.length text - at) in
      Cstruct.of_string (String.sub text at length) :: pieces (at + length))
  in
  let reader =
    Eio.Buf_read.of_flow ~initial_size:2 ~max_size (Eio.Flow.cstruct_source (pieces 0))
  in
  let rec lines taken =
    match line reader with
    | text -> lines (text :: taken)
    | exception End_of_file -> List.rev taken, End_of_input
    | exception Eio.Buf_read.Buffer_limit_exceeded -> List.rev taken, Too_long
  in
  lines []
;;

(* Every text of [length] bytes that are each a line feed, a carriage return or
   a letter. The letter at each place is its own, so bytes that moved show. *)
let rec texts length =
  if length = 0
  then [ "" ]
  else
    List.concat_map
      (fun text ->
         let letter = Char.chr (Char.code 'a' + String.length text) in
         List.map (fun last -> text ^ String.make 1 last) [ '\n'; '\r'; letter ])
      (texts (length - 1))
;;

let longest_text = 7

let test_the_lines_are_the_ones_eio_reads () =
  Eio_main.run @@ fun _env ->
  List.iter
    (fun length ->
       List.iter
         (fun text ->
            List.iter
              (fun (piece, max_size) ->
                 if
                   read Wire_line.line ~piece ~max_size text
                   <> read Eio.Buf_read.line ~piece ~max_size text
                 then failf "%S, %d bytes at a time, at most %d" text piece max_size)
              [ 1, 64; 2, 64; 3, 64; 1, 4; 3, 4 ])
         (texts length))
    (List.init (longest_text + 1) Fun.id)
;;

let test_a_line_stays_in_the_reader_until_it_is_consumed () =
  Eio_main.run @@ fun _env ->
  let reader =
    Eio.Buf_read.of_flow ~max_size:64
      (Eio.Flow.cstruct_source (List.map Cstruct.of_string [ "one t"; "wo\r\nthree"; "\n" ]))
  in
  let line = Wire_line.next reader in
  check string "another domain reads it where it is" "one two"
    (Domain.join (Domain.spawn (fun () -> Cstruct.to_string (Wire_line.text line))));
  check string "it is still the next line" "one two"
    (Cstruct.to_string (Wire_line.text (Wire_line.next reader)));
  Wire_line.consume reader line;
  check string "the next one follows it" "three" (Wire_line.line reader);
  check_raises "then the input is over" End_of_file (fun () ->
    ignore (Wire_line.line reader : string))
;;

let () =
  run "Wire line"
    [ ( "reading",
        [ test_case "the lines are the ones Eio reads" `Quick
            test_the_lines_are_the_ones_eio_reads
        ; test_case "a line stays in the reader until it is consumed" `Quick
            test_a_line_stays_in_the_reader_until_it_is_consumed
        ] )
    ]
;;
