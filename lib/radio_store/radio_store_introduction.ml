module Command = Radio_store_command
module Copy = Radio_store_copy
module Laws = Radio_speech_laws
module Panel = Radio_panel_laws
module Piece = Radio_store_piece
module Text = Radio_station.Text

open Result.Syntax

type part = Words of string | Selection | Previous

(* Locate tokens in the presenter's original words only. A title from
   the catalogue can itself contain braces. *)
let read text =
  let literal start stop tail =
    if start = stop then tail else Words (String.sub text start (stop - start)) :: tail in
  let size = String.length text in
  let token at name =
    let n = String.length name in
    at + n <= size && String.equal (String.sub text at n) name in
  let song = "{song}" and earlier = "{previous_song}" in
  let rec next start from acc =
    match String.index_from_opt text from '{' with
    | None -> List.rev (literal start size acc)
    | Some at ->
      let take name what =
        let after = at + String.length name in
        next after after (what :: literal start at acc) in
      if token at song then take song Selection
      else if token at earlier then take earlier Previous
      else next start (at + 1) acc in
  next 0 0 []

let needs_label words =
  List.exists (function Words _ -> false | Selection | Previous -> true) (read words)

let label text =
  let space = function '[' | ']' | '<' | '>' -> ' ' | c -> c in
  Text.plain ~most:600 (Text.one_line ~tabs:true (String.map space text))

let previous ~channel ~waiting (last : Piece.kept option) =
  let refuse () = Error "The previous song must be the last sound on this channel with an empty queue" in
  match last with
  | None -> refuse ()
  | Some line ->
    let p = line.piece in
    let heard = Panel.on_air p && Panel.began p && String.equal p.pc_channel channel in
    match line.title with
    | Some title when Laws.previous (p.pc_sort = Track) heard waiting ->
      let+ name = label title in
      name, p.pc_id
    | Some _ | None -> refuse ()

let expand ~selected ~previous words =
  let parts = read words in
  let* follows =
    if List.mem Previous parts then Result.map Option.some (previous ()) else Ok None in
  let selection = lazy (
    match selected with
    | None -> Error "Use {song} with a selected track"
    | Some (song : Copy.recording) -> label (song.artist ^ " - " ^ song.title)) in
  let expand = function
    | Words text -> Ok text
    | Selection -> Lazy.force selection
    | Previous -> Option.to_result (Option.map fst follows) ~none:"There is no previous song" in
  let spoken =
    let* chunks = Masc_result_list.map expand parts in
    Text.spoken ~most:600 (String.concat "" chunks) in
  match spoken with
  | Error reason -> Command.refused "invalid_input" reason
  | Ok text -> Ok (text, Option.map snd follows)
