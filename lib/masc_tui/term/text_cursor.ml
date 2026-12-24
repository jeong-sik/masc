type move =
  | Left
  | Right
  | Word_left
  | Word_right
  | Line_up
  | Line_down
  | Line_start
  | Line_end
  | Text_start
  | Text_end

type edit =
  | Insert of string
  | Backspace
  | Delete
  | Kill_word
  | Kill_line_start
  | Move of move

let line_start text at =
  match String.rindex_from_opt text (at - 1) '\n' with
  | Some newline -> newline + 1
  | None -> 0

let line_end text at =
  match String.index_from_opt text at '\n' with
  | Some newline -> newline
  | None -> String.length text

(* Folds over the characters a reader sees in [text] from [first] up to
   [last]. A line break always stands between two of them, so a fold that
   starts at the start of a line cuts none in two. *)
let fold_characters text ~first ~last f init =
  let acc = ref init in
  Grapheme.iter_all_clusters
    (String.sub text first (last - first))
    (fun ~start_offset:_ ~end_offset ~cell_width ->
      acc := f !acc ~stop:(first + end_offset) ~cell_width);
  !acc

(* Where the last character that ends at [limit] or before it ends. *)
let last_stop text ~first ~last ~limit =
  fold_characters text ~first ~last
    (fun best ~stop ~cell_width:_ -> if stop <= limit then stop else best)
    first

let past_line_break text at = Int.min (String.length text) (line_end text at + 1)

let clamp text cursor =
  let at = Int.max 0 (Int.min cursor (String.length text)) in
  last_stop text ~first:(line_start text at) ~last:(past_line_break text at)
    ~limit:at

let left text at =
  if at = 0 then 0
  else last_stop text ~first:(line_start text (at - 1)) ~last:at ~limit:(at - 1)

let right text at =
  if at = String.length text then at
  else
    fold_characters text ~first:(line_start text at)
      ~last:(past_line_break text at)
      (fun next ~stop ~cell_width:_ ->
        match next with
        | None when stop > at -> Some stop
        | None | Some _ -> next)
      None
    |> Option.value ~default:(String.length text)

let between_words = function
  | ' ' | '\t' | '\n' | '\r' | '/' -> true
  | _ -> false

let word_left text at =
  let rec skip_gap i =
    if i > 0 && between_words text.[i - 1] then skip_gap (i - 1) else i
  in
  let rec skip_word i =
    if i > 0 && not (between_words text.[i - 1]) then skip_word (i - 1) else i
  in
  clamp text (skip_word (skip_gap at))

let word_right text at =
  let len = String.length text in
  let rec skip_word i =
    if i < len && not (between_words text.[i]) then skip_word (i + 1) else i
  in
  let rec skip_gap i =
    if i < len && between_words text.[i] then skip_gap (i + 1) else i
  in
  clamp text (skip_gap (skip_word at))

let column text at =
  fold_characters text ~first:(line_start text at) ~last:at
    (fun cells ~stop:_ ~cell_width -> cells + cell_width)
    0

(* The place in the line that starts at [first] which is drawn at [column], or
   the last one before it. *)
let at_column text ~first column =
  fold_characters text ~first ~last:(line_end text first)
    (fun (place, cells) ~stop ~cell_width ->
      let cells = cells + cell_width in
      ((if cells <= column then stop else place), cells))
    (first, 0)
  |> fst

let line_up text at =
  let start = line_start text at in
  if start = 0 then 0
  else at_column text ~first:(line_start text (start - 1)) (column text at)

let line_down text at =
  let stop = line_end text at in
  if stop = String.length text then stop
  else at_column text ~first:(stop + 1) (column text at)

let moved text at = function
  | Left -> left text at
  | Right -> right text at
  | Word_left -> word_left text at
  | Word_right -> word_right text at
  | Line_up -> line_up text at
  | Line_down -> line_down text at
  | Line_start -> line_start text at
  | Line_end -> line_end text at
  | Text_start -> 0
  | Text_end -> String.length text

let cut text ~first ~last =
  ( String.sub text 0 first ^ String.sub text last (String.length text - last)
  , first )

let apply edit ~text ~cursor =
  let at = clamp text cursor in
  match edit with
  | Insert added ->
      ( String.concat ""
          [ String.sub text 0 at; added; String.sub text at (String.length text - at) ]
      , at + String.length added )
  | Backspace -> cut text ~first:(left text at) ~last:at
  | Delete -> cut text ~first:at ~last:(right text at)
  | Kill_word -> cut text ~first:(word_left text at) ~last:at
  | Kill_line_start ->
      let start = line_start text at in
      cut text ~first:(if start = at then left text at else start) ~last:at
  | Move move -> (text, moved text at move)

let edit_of_key ({ key; mods = { ctrl; alt; shift = _ } } : Input_decoder.key_event) =
  let far = ctrl || alt in
  match key with
  | Input_decoder.Char text when not far -> Some (Insert text)
  | Input_decoder.Char "a" when ctrl && not alt -> Some (Move Line_start)
  | Input_decoder.Char "e" when ctrl && not alt -> Some (Move Line_end)
  | Input_decoder.Char "u" when ctrl && not alt -> Some Kill_line_start
  | Input_decoder.Char "w" when ctrl && not alt -> Some Kill_word
  | Input_decoder.Backspace -> Some (if alt then Kill_word else Backspace)
  | Input_decoder.Delete -> Some Delete
  | Input_decoder.Left -> Some (Move (if far then Word_left else Left))
  | Input_decoder.Right -> Some (Move (if far then Word_right else Right))
  | Input_decoder.Home -> Some (Move (if far then Text_start else Line_start))
  | Input_decoder.End -> Some (Move (if far then Text_end else Line_end))
  | Input_decoder.Char _
  | Input_decoder.Enter
  | Input_decoder.Tab
  | Input_decoder.Escape
  | Input_decoder.Insert
  | Input_decoder.Up
  | Input_decoder.Down
  | Input_decoder.Page_up
  | Input_decoder.Page_down
  | Input_decoder.Function _ ->
      None

let at_end edit text = fst (apply edit ~text ~cursor:(String.length text))

let edit_at_end_of_key event =
  match edit_of_key event with
  | Some ((Insert _ | Backspace | Kill_word | Kill_line_start) as edit) ->
      Some (at_end edit)
  | Some (Delete | Move _) | None -> None
