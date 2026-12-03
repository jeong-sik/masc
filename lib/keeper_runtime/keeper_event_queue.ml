include Keeper_event_stimulus
include Keeper_event_queue_identity

type t =
  { front : stimulus list
  ; back_rev : stimulus list
  ; length : int
  }

let empty : t = { front = []; back_rev = []; length = 0 }

let length q = q.length

let is_empty q = q.length = 0

let enqueue (queue : t) (s : stimulus) : t =
  { queue with back_rev = s :: queue.back_rev; length = queue.length + 1 }

let to_list (queue : t) : stimulus list =
  match queue.back_rev with
  | [] -> queue.front
  | back_rev -> queue.front @ List.rev back_rev

let of_list (items : stimulus list) : t =
  { front = items; back_rev = []; length = List.length items }

let dequeue (queue : t) : (stimulus * t) option =
  match queue.front with
  | s :: rest -> Some (s, { queue with front = rest; length = queue.length - 1 })
  | [] ->
    (match List.rev queue.back_rev with
     | [] -> None
     | s :: rest -> Some (s, { front = rest; back_rev = []; length = queue.length - 1 }))

(* Scans both halves of the queue directly instead of rebuilding it through
   repeated [dequeue], so membership stays allocation-free. *)
let contains (queue : t) (stimulus : stimulus) : bool =
  let target = stimulus_identity stimulus in
  let same head = compare_stimulus_identity (stimulus_identity head) target = 0 in
  List.exists same queue.front || List.exists same queue.back_rev

let uniq_stimuli stimuli =
  let _, rev_acc =
    List.fold_left
      (fun (seen, acc) stimulus ->
         let key = stimulus_identity stimulus in
         if Stimulus_identity_set.mem key seen
         then seen, acc
         else Stimulus_identity_set.add key seen, stimulus :: acc)
      (Stimulus_identity_set.empty, [])
      stimuli
  in
  List.rev rev_acc

let sort_by_urgency (queue : t) : t =
  queue
  |> to_list
  |> List.stable_sort
       (fun a b -> Int.compare (urgency_rank a.urgency) (urgency_rank b.urgency))
  |> of_list

(* For a single selection, [Immediate] is served first. Between [Normal] and
   [Low], prefer the lane opposite the supplied last non-immediate urgency
   without wall-clock aging thresholds. *)
let preferred_non_immediate_urgency ~last_non_immediate_served =
  match last_non_immediate_served with
  | Some Normal -> Low
  | None | Some (Low | Immediate) -> Normal
;;

let selection_urgency_rank ~last_non_immediate_served urgency =
  match urgency with
  | Immediate -> 0
  | (Normal | Low) as candidate ->
    if candidate = preferred_non_immediate_urgency ~last_non_immediate_served then 1 else 2
;;

let compare_selection_urgency ~last_non_immediate_served left right =
  Int.compare
    (selection_urgency_rank ~last_non_immediate_served left)
    (selection_urgency_rank ~last_non_immediate_served right)
;;

let summary (queue : t) : string =
  Printf.sprintf "%d stimulus%s pending"
    queue.length
    (if queue.length = 1 then "" else "es")

let stimulus_to_yojson = Keeper_event_queue_wire.stimulus_to_yojson
let stimulus_of_yojson = Keeper_event_queue_wire.stimulus_of_yojson

let queue_to_yojson queue =
  Keeper_event_queue_wire.encode_queue ~length:(length queue) (to_list queue)

let queue_of_yojson json =
  Result.map of_list (Keeper_event_queue_wire.decode_queue_items json)
