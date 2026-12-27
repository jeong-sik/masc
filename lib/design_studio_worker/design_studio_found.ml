module Address = Design_studio_address
module Reply = Design_studio_reply

(* The words are not blank, so each step goes on. *)
let places text ~find ~from =
  let rec after from found = match String_util.find_substring ~pos:from text find with
    | Some at -> after (at + String.length find) (at :: found)
    | None -> List.rev found in
  after from []

type piece = { begins : int; ends : int; line : string }

(* The line of a place, or of a longer one what stands around it. *)
let around text ~find at =
  let first = match String.rindex_from_opt text (at - 1) '\n' with Some before -> before + 1 | None -> 0 in
  let last = Option.value (String.index_from_opt text (at + String.length find) '\n') ~default:(String.length text) in
  let low = max first (min (at - (Reply.longest_line / 2)) (last - Reply.longest_line)) in
  let begins = String_util.utf8_char_boundary text low in
  let ends = String_util.utf8_char_boundary text (min last (low + Reply.longest_line)) in
  let before = if begins > first then "… " else "" and after = if ends < last then " …" else "" in
  { begins; ends; line = before ^ String.trim (String.sub text begins (ends - begins)) ^ after }

let times = function
  | 1 -> "once"
  | count -> Printf.sprintf "%d times" count

let answer title text ~find ~from ~under ~call =
  let said = Address.quoted find in
  let where = String.uncapitalize_ascii title ^ if from > 0 then Printf.sprintf " from byte %d on" from else "" in
  let more count next = Printf.sprintf "%d more: %s" count (call next) in
  (* As many as there is room for, and the places that are left. One piece can
     show several. *)
  let rec shown room lines = function
    | [] -> List.rev lines, []
    | at :: after as left ->
      let { begins; ends; line } = around text ~find at in
      let place = Option.to_list (under begins) @ [ Printf.sprintf "from %d" begins ] in
      let line = Printf.sprintf "%s: %s" (String.concat ", " place) line in
      let room = room - String.length line - 1 in
      if room < 0 then List.rev lines, left
      else shown room (line :: lines) (List.drop_while (fun at -> at + String.length find <= ends) after) in
  match places text ~find ~from with
  | [] -> Reply.lines [ Printf.sprintf "%s stands nowhere in %s." said where ]
  | all ->
    let count = List.length all in
    let title = Printf.sprintf "%s stands %s in %s:" said (times count) where in
    let widest = more count (String.length text) in
    let lines, left = shown (Reply.most - String.length title - 1 - String.length widest) [] all in
    let rest = match left with [] -> [] | next :: _ -> [ more (List.length left) next ] in
    Reply.lines ((title :: lines) @ rest)
