(** Splitting reasoning a provider embeds in the content channel. *)

let open_tag = "<think>"
let close_tag = "</think>"

type mode =
  | Outside
  | Inside

type state =
  { mutable mode : mode
  ; mutable pending : string
  }

type snapshot = mode * string

let snapshot state = state.mode, state.pending
let restore state (mode, pending) =
  state.mode <- mode;
  state.pending <- pending

let create () = { mode = Outside; pending = "" }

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

let drop s n = String.sub s n (String.length s - n)

type segment = Text of string | Reasoning of string

let segment mode bytes =
  match mode with Outside -> Text bytes | Inside -> Reasoning bytes

let emit mode input start stop acc =
  if start = stop then acc
  else
    let bytes =
      if start = 0 && stop = String.length input then input
      else String.sub input start (stop - start) in
    segment mode bytes :: acc
;;

let rec scan state input start acc =
  let target = match state.mode with Outside -> open_tag | Inside -> close_tag in
  match find input start target with
  | Some i ->
    let acc = emit state.mode input start i acc in
    state.mode <- (match state.mode with Outside -> Inside | Inside -> Outside);
    scan state input (i + String.length target) acc
  | None ->
    let finish = String.length input in
    let possible = min (finish - start) (String.length target - 1) in
    let stop = finish - held_suffix_len input target possible in
    state.pending <- drop input stop;
    List.rev (emit state.mode input start stop acc)
;;

let feed_segments state chunk =
  let input = if state.pending = "" then chunk else state.pending ^ chunk in
  scan state input 0 []
;;

let flush_segments state =
  let rest = state.pending in
  state.pending <- "";
  if rest = "" then [] else [segment state.mode rest]
;;
