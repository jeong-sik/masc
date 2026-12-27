(** Splitting reasoning a provider embeds in the content channel. *)

let open_tag = "<think>"
let close_tag = "</think>"

type segment =
  | Text of string
  | Reasoning of string

type channel =
  | Outside
  | Inside

type t =
  { channel : channel
  ; held : string
  }

let start = { channel = Outside; held = "" }

let rec matches input start tag length =
  length = 0 ||
  let last = length - 1 in
  input.[start + last] = tag.[last] && matches input start tag last
;;

(* Both tags are fixed, nonempty strings. A chunk may contain many tags.
   Advance inside one buffer so each payload slice is copied at most once. *)
let rec find input start tag =
  let length = String.length tag in
  let last = String.length input - length in
  if start > last then None
  else match String.index_from_opt input start tag.[0] with
    | None -> None
    | Some i when i > last -> None
    | Some i as found when matches input i tag length -> found
    | Some i -> find input (i + 1) tag
;;

(* Only unconsumed bytes can belong to the next tag. *)
let rec held_suffix_len input tag k =
  if k = 0 || matches input (String.length input - k) tag k then k
  else held_suffix_len input tag (k - 1)
;;

let segment channel bytes =
  match channel with
  | Outside -> Text bytes
  | Inside -> Reasoning bytes
;;

let add channel input start stop found =
  if start = stop
  then found
  else (
    let bytes =
      if start = 0 && stop = String.length input
      then input
      else String.sub input start (stop - start)
    in
    segment channel bytes :: found)
;;

let rec scan channel input start found =
  let tag, next =
    match channel with
    | Outside -> open_tag, Inside
    | Inside -> close_tag, Outside
  in
  match find input start tag with
  | Some i ->
    scan next input (i + String.length tag) (add channel input start i found)
  | None ->
    let finish = String.length input in
    let possible = min (finish - start) (String.length tag - 1) in
    let held = held_suffix_len input tag possible in
    let stop = finish - held in
    ( { channel; held = String.sub input stop held }
    , List.rev (add channel input start stop found) )
;;

let feed t piece =
  let input = if t.held = "" then piece else t.held ^ piece in
  scan t.channel input 0 []
;;

let flush t =
  let segments = if t.held = "" then [] else [ segment t.channel t.held ] in
  { t with held = "" }, segments
;;

let segments text =
  let t, found = feed start text in
  found @ snd (flush t)
;;
