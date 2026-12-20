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

(* Compare the typed byte stream, not delta boundaries chosen by transport. *)
let[@warning "-32"] test_typed_bytes segments =
  List.concat_map (function
    | Text bytes -> List.init (String.length bytes) (fun i -> Outside, bytes.[i])
    | Reasoning bytes -> List.init (String.length bytes) (fun i -> Inside, bytes.[i])) segments

let[@warning "-32"] test_partition input cuts =
  let state = create () in
  let rec feed_from offset = function
    | [] -> feed_segments state (drop input offset)
    | cut :: rest ->
      let head = feed_segments state (String.sub input offset (cut - offset)) in
      head @ feed_from cut rest
  in
  let segments = feed_from 0 cuts in
  test_typed_bytes (segments @ flush_segments state)

let%test "ordered segments preserve text reasoning text within one delta" =
  feed_segments (create ()) "A<think>B</think>C<think>D</think>E"
  = [Text "A"; Reasoning "B"; Text "C"; Reasoning "D"; Text "E"]

let%test "every two-cut partition preserves typed bytes including partial tags" =
  let cases =
    [ "A<think>B</think>C<think>D</think>E",
      [Text "A"; Reasoning "B"; Text "C"; Reasoning "D"; Text "E"]
    ; "<think>unfinished</thi", [Reasoning "unfinished</thi"]
    ; "literal<thi", [Text "literal<thi"]
    ; "plain</think>reply", [Text "plain</think>reply"]
    ; "<think></think>reply", [Text "reply"]
    ]
  in
  List.for_all (fun (input, expected) ->
    let expected = test_typed_bytes expected in
    let len = String.length input in
    List.for_all (fun first ->
      List.for_all (fun second -> test_partition input [first; second] = expected)
        (List.init (len - first + 1) (fun i -> first + i)))
      (List.init (len + 1) Fun.id)) cases

let%test "one-byte fragments preserve UTF-8 bytes and flush only once" =
  let input = "앞<think>생각</think>뒤" in
  let expected = test_typed_bytes [Text "앞"; Reasoning "생각"; Text "뒤"] in
  let state = create () in
  let segments =
    List.init (String.length input) (fun i -> String.make 1 input.[i])
    |> List.concat_map (feed_segments state)
  in
  test_typed_bytes (segments @ flush_segments state) = expected
  && flush_segments state = []
