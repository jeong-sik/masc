module Offset_map = Map.Make (Int)

(* [pieces] maps the file offset where a piece starts to that piece. Only
   [of_read] and [append] build a value, and neither stores an empty piece, so
   the keys are exactly the running sums of the earlier piece lengths and the
   pieces cover [[0, length)] with no gap. *)
type t =
  { pieces : string Offset_map.t
  ; length : int
  }

let empty = { pieces = Offset_map.empty; length = 0 }

let of_read bytes =
  if String.length bytes = 0
  then empty
  else { pieces = Offset_map.singleton 0 bytes; length = String.length bytes }
;;

let append t piece =
  if String.length piece = 0
  then t
  else
    { pieces = Offset_map.add t.length piece t.pieces
    ; length = t.length + String.length piece
    }
;;

let length t = t.length

let fold_pieces t ~init ~f =
  Offset_map.fold (fun offset piece acc -> f acc ~offset piece) t.pieces init
;;

(* [len] bytes of [left] from [left_at] against [right] from [right_at]:
   whole eight-byte words first, then the remaining bytes one at a time. *)
let same_range left ~left_at right ~right_at ~len =
  let word_limit = len - (len land 7) in
  let rec words i =
    if i = word_limit
    then rest i
    else
      Int64.equal
        (String.get_int64_ne left (left_at + i))
        (String.get_int64_ne right (right_at + i))
      && words (i + 8)
  and rest i =
    i = len
    || (Char.equal (String.get left (left_at + i)) (String.get right (right_at + i))
        && rest (i + 1))
  in
  words 0
;;

let pieces_in_order t = Seq.map snd (Offset_map.to_seq t.pieces)

(* Walk both piece sequences in step. [left_at] and [right_at] are positions
   inside the current pieces; a used-up piece is replaced by the next one, so
   a range that crosses a piece boundary on either side is compared in parts. *)
let rec same_pieces left ~left_at left_rest right ~right_at right_rest =
  let left_remaining = String.length left - left_at in
  let right_remaining = String.length right - right_at in
  if left_remaining = 0
  then (
    match left_rest () with
    | Seq.Nil -> right_remaining = 0 && Seq.is_empty right_rest
    | Seq.Cons (next, rest) ->
      same_pieces next ~left_at:0 rest right ~right_at right_rest)
  else if right_remaining = 0
  then (
    match right_rest () with
    | Seq.Nil -> false
    | Seq.Cons (next, rest) ->
      same_pieces left ~left_at left_rest next ~right_at:0 rest)
  else (
    let len = Int.min left_remaining right_remaining in
    same_range left ~left_at right ~right_at ~len
    && same_pieces
         left
         ~left_at:(left_at + len)
         left_rest
         right
         ~right_at:(right_at + len)
         right_rest)
;;

let equal left right =
  left == right
  || (Int.equal left.length right.length
      && same_pieces
           ""
           ~left_at:0
           (pieces_in_order left)
           ""
           ~right_at:0
           (pieces_in_order right))
;;

let blit t ~src_offset dst ~dst_offset ~len =
  if len < 0
     || src_offset < 0
     || src_offset > t.length - len
     || dst_offset < 0
     || dst_offset > Bytes.length dst - len
  then invalid_arg "Private_jsonl_content.blit";
  (* After the bounds check every byte of the range is inside some piece, so
     the walk below ends by running out of [remaining], not of pieces. *)
  let rec copy pieces ~at ~remaining =
    if remaining > 0
    then (
      match pieces () with
      | Seq.Nil -> ()
      | Seq.Cons ((start, piece), rest) ->
        let piece_at = at - start in
        let count = Int.min remaining (String.length piece - piece_at) in
        Bytes.blit_string piece piece_at dst (dst_offset + (at - src_offset)) count;
        copy rest ~at:(at + count) ~remaining:(remaining - count))
  in
  match Offset_map.find_last_opt (fun start -> start <= src_offset) t.pieces with
  | None -> (* Only the empty content has no piece; the bounds check left [len = 0]. *) ()
  | Some (first, _) ->
    copy (Offset_map.to_seq_from first t.pieces) ~at:src_offset ~remaining:len
;;
