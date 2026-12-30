module Laws = Workspace_memory_narrowing_laws
module Ledger = Workspace_memory_ledger
module Request = Workspace_memory_request
module Fact_map = Ledger.Fact_map

module Fact_set = Set.Make (struct
    type t = Ledger.fact_ref

    let compare = Ledger.compare_fact_ref
  end)

module Slot_set = Set.Make (String)

type fact = Ledger.fact_ref
type slot = string

type generation =
  { lane : string
  ; requests : int
  }

type wake = Laws.wake =
  | Commit
  | Tick

let combine_wake = Laws.combine_wake
let lane_at_rest ~exhausted ~held slots = Laws.lane_at_rest exhausted held slots

type chain = Laws.chain =
  | Fresh
  | Sized_only
  | Other

type word = Laws.word =
  | Sized
  | Unsized
  | Unusable
  | Overdue
  | Quiet

(* Facts in pending order, oldest first, never empty: a batch in the list, a
   narrowed place, or one fact at the bottom. *)
type group =
  { members : fact list
  ; chain : chain
  }

(* [as_is]: asked with all its facts, not cut to the kept size. *)
type item =
  { group : group
  ; as_is : bool
  ; tick_turn : int option
  }

(* The ordinal is the position of a remaining group in this pass. It is
   neither a retry count nor a model ranking. *)
type prior_input = Unaffected | Awaiting of int | Needs_recheck
type quiet_turn = With_pool | Resume of prior_input
module Groups = Map.Make (Int)

type memory =
  { generation : generation
  ; lane_slots : slot list
  ; revision : unit ref
  ; places : item Fact_map.t
  ; refused : Slot_set.t Fact_map.t
  ; quiet : quiet_turn Fact_map.t
  ; interrupted : prior_input Fact_map.t
  ; kept_size : Request.size
  }

type pass =
  { issued_for : unit ref
  ; todo : item list
  }

type request =
  { facts : fact list
  ; size : Request.size
  ; slots : slot list
  }

type error =
  | No_item
  | Not_a_prefix_of_the_request

let error_to_string = function
  | No_item -> "the pass has no request out"
  | Not_a_prefix_of_the_request ->
    "the facts sent must be a nonempty prefix within the request size"
;;

let empty generation ~slots =
  { generation
  ; lane_slots = slots
  ; revision = ref ()
  ; places = Fact_map.empty
  ; refused = Fact_map.empty
  ; quiet = Fact_map.empty
  ; interrupted = Fact_map.empty
  ; kept_size = Request.Fill_frame
  }
;;

let restart memory ~requests =
  empty { memory.generation with requests } ~slots:memory.lane_slots
;;

let size memory = memory.kept_size

let refused_by memory fact slot =
  match Fact_map.find_opt fact memory.refused with
  | Some slots -> Slot_set.mem slot slots
  | None -> false
;;

let unrefused memory fact =
  Laws.free_for_walk (refused_by memory fact) memory.lane_slots
;;

let all_refused memory fact =
  Laws.all_refused (refused_by memory fact) memory.lane_slots
;;

(* Model [Walked]: a one-fact request walks the slots that have not refused
   it. *)
let walked memory = function
  | [ fact ] -> unrefused memory fact
  | [] | _ :: _ :: _ -> memory.lane_slots
;;

(* Model [WaitingPlace]: a place waits for the tick unless it is one fact
   every slot refused. *)
let waits memory group =
  match group.members with
  | [ fact ] -> not (all_refused memory fact)
  | _ :: _ :: _ -> true
  | [] -> false
;;

let set_aside memory =
  Fact_map.fold
    (fun _ item acc ->
       match item.group.members with
       | [ fact ] when all_refused memory fact -> fact :: acc
       | [ _ ] | [] | _ :: _ :: _ -> acc)
    memory.places
    []
;;

let waiting memory =
  not (Fact_map.is_empty memory.quiet) || Fact_map.exists (fun _ item -> waits memory item.group) memory.places
;;

let same_generation left right =
  String.equal left.lane right.lane && Int.equal left.requests right.requests
;;

let holds memory ~generation ~slots =
  same_generation memory.generation generation
  && List.equal String.equal memory.lane_slots slots
;;

(* A fresh allocation identifies the one outstanding request. No counter
   can wrap and a generation reset never reuses an old token. *)
let live ?(stopped = false) memory pass =
  Laws.may_publish ( == ) stopped pass.issued_for memory.revision
;;

let issue memory todo =
  let revision = ref () in
  { memory with revision }, { issued_for = revision; todo }
;;

(* Different places never overlap. An answered prefix therefore touches
   at most the place keyed by its first member. *)
let save item places =
  match item.group.members with
  | [] -> places
  | first :: _ -> Fact_map.add first item places
;;

let unique_pending pending =
  let seen, rev =
    List.fold_left
      (fun (seen, rev) fact ->
        if Fact_set.mem fact seen then seen, rev else Fact_set.add fact seen, fact :: rev)
      (Fact_set.empty, [])
      pending
  in
  seen, List.rev rev
;;

let fresh_item = function
  | [] -> []
  | _ :: _ as members -> [ { group = { members; chain = Fresh }; as_is = false; tick_turn = None } ]
;;

(* A busy first frame can retire the whole selection. Preserve the turn
   of each group still behind it: after A and then B are withdrawn, C
   must not be sent back behind A. Only this read's eligible pool supplies
   members and the order within a group. Retrieval still sees every source. *)
let fresh_items ~interrupted ~pending ~unavailable pool =
  let changed fact = function
    | Awaiting _ -> false
    | Needs_recheck -> not (unavailable fact)
    | Unaffected -> not (Fact_set.mem fact pending || unavailable fact)
  in
  if Fact_map.exists changed interrupted
  then (
    let prior, later = List.partition (fun fact -> Fact_map.find_opt fact interrupted = Some Unaffected) pool in
    let queued, retry, new_facts =
      List.fold_left (fun (groups, retry, arrivals) fact ->
        match Fact_map.find_opt fact interrupted with
        | Some (Awaiting position) ->
          let prepend members = Some (fact :: Option.value members ~default:[]) in
          Groups.update position prepend groups, retry, arrivals
        | Some Needs_recheck -> groups, fact :: retry, arrivals
        | None | Some Unaffected -> groups, retry, fact :: arrivals)
        (Groups.empty, [], []) later
    in
    (* Without a remaining group there is no turn to protect. Refill
       the frame as usual, including any newly arrived facts. *)
    if Groups.is_empty queued then fresh_item prior @ fresh_item later
    else
      let waiting = Groups.bindings queued |> List.concat_map (fun (_, rev) -> fresh_item (List.rev rev)) in
      fresh_item prior @ waiting @ fresh_item (List.rev retry) @ fresh_item (List.rev new_facts))
  else fresh_item pool
;;

let retain memory pending_set ~unavailable =
  let ready fact = Fact_set.mem fact pending_set in
  let still fact = ready fact || unavailable fact in
  let places =
    Fact_map.fold
      (fun _ item kept ->
        (* The unavailable part must neither hide a readable sibling nor
           be included in a request with missing bytes. Keep each part
           separate, even after the store becomes readable again. *)
        let visible, absent = List.partition ready item.group.members in
        let keep members = save { item with group = { item.group with members } } in
        kept |> keep visible |> keep (List.filter unavailable absent))
      memory.places
      Fact_map.empty
  in
  (* A commit observes quiet subjects but cannot ask them. Transfer
     their turns to the waiting entries before retiring this observation.
     An actual walk removes the entry, even if it hears silence again. *)
  let quiet = Fact_map.filter_map (fun fact prior ->
    if not (still fact) then None
    else match Fact_map.find_opt fact memory.interrupted with
      | None -> Some prior
      | Some turn -> Some (Resume turn)) memory.quiet
  in
  { memory with
    places
  ; refused = Fact_map.filter (fun fact _ -> still fact) memory.refused
  ; quiet
  ; interrupted = Fact_map.empty
  }
;;

let reconcile_pending ?(unavailable = fun _ -> false) memory ~pending =
  let memory = retain memory (Fact_set.of_list pending) ~unavailable in
  { memory with revision = ref () }
;;

(* Only the already eligible places go through here. The ordinary order
   remains the order of the new read for places without a saved turn. *)
let in_tick_order places =
  let compare left right =
    match left.tick_turn, right.tick_turn with
    | Some l, Some r -> Int.compare l r
    | Some _, None -> -1
    | None, Some _ -> 1
    | None, None -> 0
  in
  if List.exists (fun place -> Option.is_some place.tick_turn) places
  then List.stable_sort compare places
  else places
;;

(* When a tick follows a withdrawal directly the ordinary grouping already
   covers the selection. After intervening commits recover just the quiet
   subjects whose turns still compete with a changed subject. *)
let pool_items ~wake ~quiet ~interrupted ~pending ~unavailable pool =
  let offer interrupted = fresh_items ~interrupted ~pending ~unavailable in
  match wake with
  | Commit -> offer interrupted pool
  | Tick ->
    let held = Fact_map.filter_map (fun fact -> function
      | Resume turn when Fact_set.mem fact pending && not (Fact_map.mem fact interrupted) -> Some turn
      | With_pool | Resume _ -> None) quiet
    in
    if Fact_map.exists (fun _ state -> state = Needs_recheck) held
       && Fact_map.exists (fun _ state -> state <> Needs_recheck) held
    then (
      let resumed, rest = List.partition (fun fact -> Fact_map.mem fact held) pool in
      offer held resumed @ offer interrupted rest)
    else offer interrupted pool
;;

let start ?(unavailable = fun _ -> false) memory ~generation ~slots ~wake ~pending =
  let memory = if holds memory ~generation ~slots then memory else empty generation ~slots in
  let interrupted = memory.interrupted in
  let pending_set, pending =
    unique_pending (List.filter (fun f -> not (unavailable f)) pending)
  in
  let memory = retain memory pending_set ~unavailable in
  let places = memory.places in
  let placed =
    Fact_map.fold
      (fun _ item set -> List.fold_left (fun acc fact -> Fact_set.add fact acc) set item.group.members)
      places
      Fact_set.empty
  in
  let pool =
    List.filter
      (fun fact ->
         Laws.in_pool wake (Fact_set.mem fact placed) (Fact_map.mem fact memory.quiet))
      pending
  in
  let back =
    match wake with
    | Commit -> []
    | Tick ->
      List.filter_map
        (fun fact ->
           match Fact_map.find_opt fact places with
           | Some item when waits memory item.group -> Some item
           | Some _ | None -> None)
        pending
      |> in_tick_order
  in
  let items = pool_items ~wake ~quiet:memory.quiet ~interrupted ~pending:pending_set ~unavailable pool in
  issue memory (items @ back)
;;

let cap_for memory item =
  let kept = match memory.kept_size with
    | Request.Fill_frame -> None
    | Request.Up_to count -> Some count
  in
  Laws.request_cap item.as_is kept item.group.members
;;

let next memory pass =
  if not (live memory pass)
  then None
  else (
    match pass.todo with
    | [] -> None
    | item :: _ ->
      let size = match cap_for memory item with
        | Some count -> Request.Up_to count
        | None -> Request.Fill_frame
      in
      Some { facts = item.group.members; size; slots = walked memory item.group.members })
;;

(* Apply a frame cut to the issued item only. Save its unasked suffix
   when it came from a place, even if the host never starts another walk. *)
let take memory pass ~sent =
  match pass.todo, sent with
  | [], _ -> Error No_item
  | _ :: _, [] -> Error Not_a_prefix_of_the_request
  | item :: later, first :: _ ->
    let cap = cap_for memory item in
    let equal x y = Ledger.compare_fact_ref x y = 0 in
    match Laws.take_request equal cap sent item.group.members with
    | None -> Error Not_a_prefix_of_the_request
    | Some rest ->
      let suffix = { item with group = { item.group with members = rest }; as_is = false } in
      let later = match rest with
        | [] -> later
        | _ :: _ -> suffix :: later
      in
      let place = Fact_map.find_opt first memory.places |> Option.map (fun original -> first, original) in
      let places =
        if Option.is_some place then save suffix (Fact_map.remove first memory.places) else memory.places
      in
      let quiet = List.fold_left (Fun.flip Fact_map.remove) memory.quiet sent in
      Ok ({ memory with places; quiet }, { item.group with members = sent }, later, place)
;;

let ended pass = { pass with todo = [] }

(* A commit may run between ticks and even narrow other facts. Keep turns
   already promised, then the other places in this walk, then the withdrawn
   place. The provisional suffix from [take] is not a separate place:
   the entire original request still owns a single turn. *)
let defer_place places (first, original) later =
  let promised =
    Fact_map.fold (fun key item acc ->
      if Option.is_some item.tick_turn && Ledger.compare_fact_ref first key <> 0
      then item :: acc else acc) places []
    |> in_tick_order
  in
  let waiting = List.filter_map (fun item ->
    match item.group.members with
    | [] -> None
    | head :: _ ->
      (match Fact_map.find_opt head places with
       | Some { tick_turn = None; _ } as place -> place
       | Some _ | None -> None)) later
  in
  let enqueue (next, places) item =
    next + 1, save { item with tick_turn = Some next } places
  in
  let queue = List.fold_left enqueue (0, places) promised in
  let queue = List.fold_left enqueue queue waiting in
  snd (enqueue queue original)
;;

(* Validate the issued prefix without consuming it. In particular, do
   not keep [take]'s changes to the quiet set or to any narrowed place. *)
let input_changed memory pass ~sent ~affected =
  if not (live memory pass)
  then Ok (memory, ended pass)
  else
    Result.map
      (fun (_, asked, later, place) ->
         match place with
         | Some original ->
           issue { memory with places = defer_place memory.places original later } []
         | None ->
             let failed = Fact_set.of_list affected in
             let selected = List.fold_left (fun prior fact ->
                 let state = if Fact_set.mem fact failed then Needs_recheck else Unaffected in
                 Fact_map.add fact state prior) Fact_map.empty asked.members in
             let remember (position, prior) item =
               let queue prior fact = Fact_map.add fact (Awaiting position) prior in
               position + 1, List.fold_left queue prior item.group.members
             in
             let interrupted = snd (List.fold_left remember (0, selected) later) in
             issue { memory with interrupted } [])
      (take memory pass ~sent)
;;

let answered memory pass ~sent =
  if not (live memory pass)
  then Ok (memory, ended pass)
  else
    Result.map
      (fun (memory, asked, later, _) ->
         let refused = List.fold_left (fun map fact -> Fact_map.remove fact map) memory.refused sent in
         let kept_size =
           if Laws.remember_size asked.chain
           then Request.Up_to (List.length sent)
           else memory.kept_size
         in
         issue { memory with refused; kept_size } later)
      (take memory pass ~sent)
;;

let word_of heard slot =
  match List.find_opt (fun (said_by, _) -> String.equal said_by slot) heard with
  | Some (_, word) -> word
  | None -> Quiet
;;

(* Model [Narrow]: the older half next as it is, then the newer half made
   again on its own. *)
let narrow memory ~asked ~later ~chain =
  let left, right = Laws.halves asked.members in
  let older = { group = { members = left; chain }; as_is = true; tick_turn = None }
  and newer = { group = { members = right; chain }; as_is = false; tick_turn = None } in
  let places = memory.places |> save older |> save newer in
  issue { memory with places } (older :: newer :: later)
;;

let place memory ~asked ~later ~refused =
  let placed = { group = asked; as_is = true; tick_turn = None } in
  issue { memory with places = save placed memory.places; refused } later
;;

let mark_refusals memory fact words =
  let marks = Slot_set.of_list (Laws.refusal_marks words) in
  if Slot_set.is_empty marks
  then memory.refused
  else
    Fact_map.update
      fact
      (function
        | None -> Some marks
        | Some known -> Some (Slot_set.union known marks))
      memory.refused
;;

let unanswered memory pass ~sent ~heard =
  if not (live memory pass)
  then Ok (memory, ended pass)
  else
    Result.map
      (fun (memory, asked, later, original) ->
         let words = List.map (fun slot -> slot, word_of heard slot) (walked memory asked.members) in
         let single =
           match asked.members with
           | [ fact ] -> Some fact
           | [] | _ :: _ :: _ -> None
         in
         match
           Laws.decide_unanswered (Option.is_some single) (Option.is_some original) asked.chain (List.map snd words)
         with
         | Laws.Divide chain -> narrow memory ~asked ~later ~chain
         | Laws.Wait_for_tick ->
           let quiet = List.fold_left (fun waiting fact -> Fact_map.add fact With_pool waiting)
               memory.quiet asked.members in
           issue { memory with quiet } later
         | Laws.Keep_place -> place memory ~asked ~later ~refused:memory.refused
         | Laws.Keep_single ->
           let refused = Option.fold ~none:memory.refused
               ~some:(fun fact -> mark_refusals memory fact words) single in
           place memory ~asked ~later ~refused)
      (take memory pass ~sent)
;;
