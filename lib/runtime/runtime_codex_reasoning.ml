open Result.Syntax
module Text = Runtime_codex_streamed_text
module Id_map = Map.Make (String)

(* The summaries, then the content. *)
module Part_map = Map.Make (struct
    type t = Runtime_codex_turn.reasoning_part

    let compare (left : t) (right : t) =
      match left, right with
      | Summary left, Summary right | Content left, Content right -> Int.compare left right
      | Summary _, Content _ -> -1
      | Content _, Summary _ -> 1
    ;;
  end)

type item =
  { parts : Text.t Part_map.t
  ; completed : bool
  }

type t = item Id_map.t

let empty = Id_map.empty
let unseen = { parts = Part_map.empty; completed = false }
let find item_id t = Option.value (Id_map.find_opt item_id t) ~default:unseen
let text part parts = Option.value (Part_map.find_opt part parts) ~default:Text.empty

let piece ~item_id ~part piece t =
  let item = find item_id t in
  if item.completed
  then Error "reasoning delta arrived after item completion"
  else (
    let parts = Part_map.add part (Text.add piece (text part item.parts)) item.parts in
    Ok (Id_map.add item_id { item with parts } t))
;;

let ended item_id part = Runtime_codex_turn.Thinking_completed { item_id; part }

(* A part is over when its item is, so a part of a completed item ended before. *)
let completed_part ~item_id item (part, whole) =
  match Text.rest (text part item.parts) ~whole with
  | None -> Error "completed reasoning conflicts with streamed content"
  | Some rest when item.completed && not (String.equal rest "") ->
    Error "completed reasoning changed after its content boundary"
  | Some rest ->
    let delta =
      if String.equal rest ""
      then []
      else [ Runtime_codex_turn.Thinking_delta { item_id; part; delta = rest } ]
    in
    let ended_before = item.completed && Part_map.mem part item.parts in
    Ok (if ended_before then delta else delta @ [ ended item_id part ])
;;

let completed ~item_id whole_parts t =
  let item = find item_id t in
  let+ repeated = Masc_result_list.map (completed_part ~item_id item) whole_parts in
  let whole = Part_map.of_list (List.map (fun (part, s) -> part, Text.whole s) whole_parts) in
  let left_out =
    if item.completed
    then []
    else
      Part_map.bindings item.parts
      |> List.filter_map (fun (part, _) ->
        if Part_map.mem part whole then None else Some (ended item_id part))
  in
  let parts = Part_map.union (fun _ whole _ -> Some whole) whole item.parts in
  Id_map.add item_id { parts; completed = true } t, List.concat repeated @ left_out
;;
