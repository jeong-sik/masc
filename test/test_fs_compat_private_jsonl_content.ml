(* RFC a-board-ledger-snapshot-holds-pieces-so-an-append-copies-one-line, T1:
   the same bytes split into pieces at different places compare equal and
   copy out the same, and one changed byte makes them differ. The split
   places sit on and around eight-byte word boundaries and the 64 KiB read
   boundaries where the file comparison refills its buffer. *)
open Alcotest
module Content = Fs_compat.Private_jsonl_content

let word_bytes = 8
let read_chunk_bytes = 65_536
let row_bytes = 97

let sample_length = (3 * read_chunk_bytes) + 37

(* JSONL-like text: printable bytes that change from one position to the next,
   with a newline closing every row. *)
let sample =
  String.init sample_length (fun i ->
    if i mod row_bytes = row_bytes - 1
    then '\n'
    else Char.chr (Char.code '!' + (i * 31 mod 94)))
;;

let around boundary = [ boundary - 1; boundary; boundary + 1 ]

let boundaries =
  List.concat_map
    around
    [ word_bytes
    ; 2 * word_bytes
    ; read_chunk_bytes
    ; 2 * read_chunk_bytes
    ; 3 * read_chunk_bytes
    ]
;;

(* Cut [bytes] at strictly increasing [points] inside it. *)
let pieces_at points bytes =
  let rec cut start = function
    | [] -> [ String.sub bytes start (String.length bytes - start) ]
    | point :: rest -> String.sub bytes start (point - start) :: cut point rest
  in
  cut 0 points
;;

let content_of_pieces = function
  | [] -> Content.of_read ""
  | first :: rest -> List.fold_left Content.append (Content.of_read first) rest
;;

let split_at points bytes = content_of_pieces (pieces_at points bytes)

(* Each boundary alone, every boundary at once, and one-byte pieces across the
   first two words followed by the rest. *)
let splits =
  List.map (fun point -> [ point ]) boundaries
  @ [ boundaries; List.init ((2 * word_bytes) + 1) (fun i -> i + 1) ]
;;

let whole = Content.of_read sample

let split_name points =
  String.concat "," (List.map string_of_int points)
;;

let test_split_equals_whole () =
  List.iter
    (fun points ->
       let split = split_at points sample in
       let name = split_name points in
       check int ("length " ^ name) sample_length (Content.length split);
       check bool ("split = whole " ^ name) true (Content.equal split whole);
       check bool ("whole = split " ^ name) true (Content.equal whole split);
       check bool ("all boundaries = " ^ name) true
         (Content.equal (split_at boundaries sample) split))
    splits
;;

let window_lengths = [ 1; word_bytes - 1; word_bytes; word_bytes + 1; read_chunk_bytes + 3 ]
let window_starts boundary = [ boundary - word_bytes - 1; boundary - 1; boundary; boundary + 1 ]

(* Copy into a buffer with a margin on each side so a write outside the
   requested range shows up as a changed margin byte. *)
let margin = 3
let margin_byte = '\000'

let check_blit content ~name ~src_offset ~len =
  let dst = Bytes.make (len + (2 * margin)) margin_byte in
  Content.blit content ~src_offset dst ~dst_offset:margin ~len;
  let label = Printf.sprintf "%s blit %d+%d" name src_offset len in
  check string label (String.sub sample src_offset len) (Bytes.sub_string dst margin len);
  check string (label ^ " margins")
    (String.make (2 * margin) margin_byte)
    (Bytes.sub_string dst 0 margin ^ Bytes.sub_string dst (margin + len) margin)
;;

let test_blit_matches_whole () =
  List.iter
    (fun points ->
       let content = split_at points sample in
       let name = split_name points in
       check_blit content ~name ~src_offset:0 ~len:sample_length;
       List.iter
         (fun boundary ->
            List.iter
              (fun src_offset ->
                 List.iter
                   (fun len ->
                      if src_offset >= 0 && src_offset + len <= sample_length
                      then check_blit content ~name ~src_offset ~len)
                   window_lengths)
              (window_starts boundary))
         boundaries)
    splits
;;

let changed_positions =
  [ 0
  ; word_bytes - 1
  ; word_bytes
  ; read_chunk_bytes - 1
  ; read_chunk_bytes
  ; read_chunk_bytes + 1
  ; sample_length - 1
  ]
;;

let with_byte_changed position =
  let bytes = Bytes.of_string sample in
  let flipped = Char.chr (Char.code (Bytes.get bytes position) lxor 1) in
  Bytes.set bytes position flipped;
  Bytes.unsafe_to_string bytes
;;

let test_one_changed_byte_differs () =
  List.iter
    (fun position ->
       let changed = with_byte_changed position in
       List.iter
         (fun points ->
            let label = Printf.sprintf "byte %d, split %s" position (split_name points) in
            let changed_split = split_at points changed in
            check bool (label ^ " vs whole") false (Content.equal changed_split whole);
            check bool (label ^ " whole vs") false (Content.equal whole changed_split);
            check bool (label ^ " vs same split") false
              (Content.equal changed_split (split_at points sample)))
         splits)
    changed_positions;
  check bool "one more byte differs" false (Content.equal (Content.append whole "\n") whole);
  check bool "one byte fewer differs" false
    (Content.equal (Content.of_read (String.sub sample 0 (sample_length - 1))) whole)
;;

let pieces_of content =
  List.rev
    (Content.fold_pieces content ~init:[] ~f:(fun acc ~offset piece -> (offset, piece) :: acc))
;;

let test_append_keeps_earlier_pieces () =
  let pieces = pieces_at boundaries sample in
  let content = content_of_pieces pieces in
  let folded = pieces_of content in
  check int "one fold step per piece" (List.length pieces) (List.length folded);
  let _ : int =
    List.fold_left2
      (fun expected_offset piece (offset, folded_piece) ->
         check int "piece offset is the running length" expected_offset offset;
         check bool "fold gives the appended string itself" true (piece == folded_piece);
         expected_offset + String.length piece)
      0
      pieces
      folded
  in
  let row = "{\"id\":\"appended\"}\n" in
  let appended = Content.append content row in
  check int "append adds the row length" (sample_length + String.length row)
    (Content.length appended);
  (match List.rev (pieces_of appended) with
   | (offset, last) :: earlier ->
     check int "row starts at the old end" sample_length offset;
     check bool "row is its own piece" true (last == row);
     check bool "earlier pieces are the same strings" true
       (List.for_all2 (fun (_, before) (_, after) -> before == after) folded (List.rev earlier))
   | [] -> fail "appended content has no piece");
  check bool "physically equal content is equal" true (Content.equal appended appended);
  let unchanged = Content.append content "" in
  check int "empty append keeps the length" sample_length (Content.length unchanged);
  check bool "empty append keeps the bytes" true (Content.equal unchanged content)
;;

let test_empty_content () =
  let empty = Content.of_read "" in
  check int "empty length" 0 (Content.length empty);
  check int "no pieces" 0 (List.length (pieces_of empty));
  check bool "empty equals empty append" true (Content.equal empty (Content.append empty ""));
  check bool "empty differs from one byte" false (Content.equal empty (Content.of_read "\n"));
  let dst = Bytes.make margin margin_byte in
  Content.blit empty ~src_offset:0 dst ~dst_offset:0 ~len:0;
  check string "zero-length blit leaves the buffer" (String.make margin margin_byte)
    (Bytes.to_string dst)
;;

let blit_refused = Invalid_argument "Private_jsonl_content.blit"

let test_blit_refuses_out_of_range () =
  let dst = Bytes.create word_bytes in
  let attempt ~src_offset ~dst_offset ~len () =
    Content.blit whole ~src_offset dst ~dst_offset ~len
  in
  check_raises "negative length" blit_refused (attempt ~src_offset:0 ~dst_offset:0 ~len:(-1));
  check_raises "negative source" blit_refused (attempt ~src_offset:(-1) ~dst_offset:0 ~len:1);
  check_raises "past the content end" blit_refused
    (attempt ~src_offset:(sample_length - 1) ~dst_offset:0 ~len:2);
  check_raises "negative destination" blit_refused (attempt ~src_offset:0 ~dst_offset:(-1) ~len:1);
  check_raises "past the buffer end" blit_refused
    (attempt ~src_offset:0 ~dst_offset:1 ~len:word_bytes)
;;

let () =
  run
    "fs_compat_private_jsonl_content"
    [ ( "pieces"
      , [ test_case "split bytes equal the whole" `Quick test_split_equals_whole
        ; test_case "blit across pieces matches the whole" `Quick test_blit_matches_whole
        ; test_case "one changed byte differs" `Quick test_one_changed_byte_differs
        ; test_case "append keeps earlier pieces" `Quick test_append_keeps_earlier_pieces
        ; test_case "empty content" `Quick test_empty_content
        ; test_case "blit refuses out-of-range requests" `Quick
            test_blit_refuses_out_of_range
        ] )
    ]
;;
