module Names = Map.Make (String)
module Goals = Set.Make (String)
module Grant_key = struct
  type t = string * string
  let compare (keeper, reason) (keeper', reason') =
    match String.compare keeper keeper' with
    | 0 -> String.compare reason reason'
    | order -> order
end
module Grants = Set.Make (Grant_key)
(* The amount is part of the key so reusing a reason with a different
   amount is a new gift; an exact replay of the same row stays refused. *)
module Gift_key = struct
  type t = string * string * string * int
  let compare (from_keeper, to_keeper, reason, amount_milli)
      (from_keeper', to_keeper', reason', amount_milli') =
    match String.compare from_keeper from_keeper' with
    | 0 ->
      (match String.compare to_keeper to_keeper' with
       | 0 ->
         (match String.compare reason reason' with
          | 0 -> Int.compare amount_milli amount_milli'
          | order -> order)
       | order -> order)
    | order -> order
end
module Gifts = Set.Make (Gift_key)

(* A read or a policy change can advance decay without recording a transfer. *)
type wallet_clock =
  { last_event : Candle_time.t
  ; decayed_through : Candle_time.t
  }

let record_event ~at keeper clocks =
  Names.add keeper { last_event = at; decayed_through = at } clocks

type t =
  { balances : int Names.t
  ; decayed : Z.t Names.t
  ; clocks : wallet_clock Names.t
  ; half_life : Candle_decay.half_life option
  ; through_at : Candle_time.t option
  ; issued : Z.t
  ; burned : Z.t
  ; paid_goals : Goals.t
  ; grants : Grants.t
  ; gifts : Gifts.t
  ; owned : Keeper_portrait_item.t list Names.t
  ; selections : (Keeper_portrait_item.slot * Candle_event.equipment_choice) list Names.t
  }

type error =
  | Missing_half_life
  | Clock_reversed of {previous : Candle_time.t; actual : Candle_time.t}
  | Invalid_half_life of Candle_decay.error
  | Decay_failed of {keeper : string; error : Candle_decay.error}
  | Duplicate_payment of string
  | Balance_overflow of string
  | Negative_purchase of string
  | Invalid_grant of { keeper : string; amount_milli : int }
  | Duplicate_grant of { keeper : string; reason : string }
  | Invalid_gift of { from_keeper : string; to_keeper : string; amount_milli : int }
  | Duplicate_gift of { from_keeper : string; to_keeper : string; reason : string }
  | Unowned_gift of { keeper : string; item : Keeper_portrait_item.t }
  | Unowned_equipment of {keeper : string; item : Keeper_portrait_item.t}
  | Wrong_equipment_slot of Keeper_portrait_item.t
  | Already_owned of
      { keeper : string
      ; item : Keeper_portrait_item.t
      }
  | Insufficient_balance of
      { keeper : string
      ; available_milli : int
      ; required_milli : int
      }

let error_to_string = function
  | Missing_half_life -> "Candle money requires an explicit half-life record"
  | Clock_reversed {previous;actual} ->
    Printf.sprintf "Candle money clock moved backwards from %s to %s"
      (Candle_time.to_rfc3339 previous) (Candle_time.to_rfc3339 actual)
  | Invalid_half_life error -> Candle_decay.error_to_string error
  | Decay_failed {keeper;error} ->
    Printf.sprintf "Candle interval for %s is invalid: %s" keeper (Candle_decay.error_to_string error)
  | Duplicate_payment goal -> "duplicate payment for Goal " ^ goal
  | Balance_overflow keeper -> "cumulative Candle balance overflows for " ^ keeper
  | Unowned_equipment {keeper;item} -> keeper ^ " does not own " ^ Keeper_portrait_item.id item
  | Wrong_equipment_slot item -> "wrong equipment slot for " ^ Keeper_portrait_item.id item
  | Negative_purchase keeper -> "negative purchase amount for " ^ keeper
  | Invalid_grant { keeper; amount_milli } ->
    Printf.sprintf "invalid grant of %d milli-Candle to %s" amount_milli keeper
  | Duplicate_grant { keeper; reason } ->
    Printf.sprintf "%s was already granted %S" keeper reason
  | Invalid_gift { from_keeper; to_keeper; amount_milli } ->
    Printf.sprintf "invalid gift of %d milli-Candle from %s to %s" amount_milli from_keeper to_keeper
  | Duplicate_gift { from_keeper; to_keeper; reason } ->
    Printf.sprintf "%s already gifted %S to %s" from_keeper reason to_keeper
  | Unowned_gift { keeper; item } ->
    Printf.sprintf "%s does not own %s" keeper (Keeper_portrait_item.id item)
  | Already_owned { keeper; item } ->
    Printf.sprintf "%s already owns %s" keeper (Keeper_portrait_item.id item)
  | Insufficient_balance { keeper; available_milli; required_milli } ->
    Printf.sprintf
      "%s has %d milli-Candle; this item costs %d"
      keeper
      available_milli
      required_milli
;;

let empty = { balances = Names.empty; decayed = Names.empty; clocks = Names.empty;
  half_life = None; through_at = None;
  issued = Z.zero; burned = Z.zero; paid_goals = Goals.empty; grants = Grants.empty;
  gifts = Gifts.empty; owned = Names.empty; selections = Names.empty }

let half_life state = state.half_life

type supply =
  { issued_milli : string
  ; burned_milli : string
  ; circulating_milli : string
  }

let supply state =
  { issued_milli = Z.to_string state.issued
  ; burned_milli = Z.to_string state.burned
  ; circulating_milli = Z.to_string (Z.sub state.issued state.burned)
  }

let balance state ~keeper =
  match Names.find_opt keeper state.balances with
  | Some amount -> amount
  | None -> 0
;;

let decayed_milli state ~keeper =
  match Names.find_opt keeper state.decayed with
  | Some amount -> amount
  | None -> Z.zero
;;

let last_event_at state ~keeper =
  Option.map (fun clock -> clock.last_event) (Names.find_opt keeper state.clocks)
;;

type supply_summary =
  { total_supply_milli : Z.t
  ; active_keepers : int
  }

let supply_summary ?(min_active_balance_milli = 1) state =
  let threshold = Int.max 1 min_active_balance_milli in
  Names.fold
    (fun _ amount acc ->
       if amount > 0
       then
         { total_supply_milli = Z.add acc.total_supply_milli (Z.of_int amount)
         ; active_keepers =
             (if amount >= threshold then acc.active_keepers + 1 else acc.active_keepers)
         }
       else acc)
    state.balances
    { total_supply_milli = Z.zero; active_keepers = 0 }
;;

let owned state ~keeper =
  let items =
    match Names.find_opt keeper state.owned with
    | Some items -> items
    | None -> []
  in
  List.filter (fun item -> List.mem item items) Keeper_portrait_item.all
;;

let same_owned (left : t) (right : t) = left.owned == right.owned
;;

open Result.Syntax

let stamp state ~at =
  match state.through_at with
  | Some previous when Candle_time.compare at previous < 0 ->
    Error (Clock_reversed {previous;actual=at})
  | Some _ | None -> Ok {state with through_at=Some at}
;;

let advance_keeper state ~at ~keeper =
  match Names.find_opt keeper state.clocks with
  | None -> Ok state
  | Some clock ->
    let since = clock.decayed_through in
    let* half_life = match state.half_life with
      | None -> Error Missing_half_life | Some half_life -> Ok half_life in
    let previous = balance state ~keeper in
    let* remaining = Candle_decay.remaining ~half_life ~since ~at ~amount_milli:previous
      |> Result.map_error (fun error -> Decay_failed {keeper;error}) in
    let loss = Z.of_int (previous - remaining) in
    let decayed =
      if Z.equal loss Z.zero && not (Names.mem keeper state.decayed)
      then state.decayed
      else Names.add keeper (Z.add (decayed_milli state ~keeper) loss) state.decayed
    in
    Ok {state with
      balances = Names.add keeper remaining state.balances;
      decayed;
      clocks = Names.add keeper { clock with decayed_through = at } state.clocks;
      burned = Z.add state.burned loss}
;;

let advance_all state ~at =
  Names.fold (fun keeper _ result ->
    let* state = result in
    advance_keeper state ~at ~keeper) state.balances (Ok state)
;;

let supply_summary_at ?min_active_balance_milli state ~now =
  let* state = stamp state ~at:now in
  let* state = advance_all state ~at:now in
  Ok (supply_summary ?min_active_balance_milli state)
;;

let set_half_life state ~at half_life =
  let* (_ : int) = Candle_decay.remaining ~half_life ~since:at ~at ~amount_milli:0
    |> Result.map_error (fun error -> Invalid_half_life error) in
  let* state = stamp state ~at in
  if state.half_life = Some half_life then Ok state
  else
    let* state = advance_all state ~at in
    Ok {state with half_life=Some half_life}
;;

let credit state ~at (payment : Candle_payment.t) =
  let* () = match state.half_life with None -> Error Missing_half_life | Some _ -> Ok () in
  let* state = stamp state ~at in
  let goal = payment.identity.goal_id in
  if Goals.mem goal state.paid_goals
  then Error (Duplicate_payment goal)
  else (
    let rec add state = function
      | [] -> Ok { state with paid_goals = Goals.add goal state.paid_goals }
      | (allocation : Candle_payment.allocation) :: rest ->
        let* state = advance_keeper state ~at ~keeper:allocation.keeper in
        let current = balance state ~keeper:allocation.keeper in
        if allocation.amount_milli > max_int - current
        then Error (Balance_overflow allocation.keeper)
        else
          add {state with
            balances=Names.add allocation.keeper (current + allocation.amount_milli) state.balances;
            clocks=record_event ~at allocation.keeper state.clocks;
            issued=Z.add state.issued (Z.of_int allocation.amount_milli)} rest
    in
    add state payment.allocations)
;;

let buy_for_inventory state ~at ~keeper ~item ~amount_milli =
  let* () = match state.half_life with None -> Error Missing_half_life | Some _ -> Ok () in
  let* state = stamp state ~at in
  let* state = advance_keeper state ~at ~keeper in
  let items = owned state ~keeper in
  let available_milli = balance state ~keeper in
  if amount_milli < 0
  then Error (Negative_purchase keeper)
  else if List.mem item items
  then Error (Already_owned { keeper; item })
  else if amount_milli > available_milli
  then
    Error
      (Insufficient_balance { keeper; available_milli; required_milli = amount_milli })
  else
    Ok
      { state with
        balances = Names.add keeper (available_milli - amount_milli) state.balances
      ; clocks = record_event ~at keeper state.clocks
      ; burned = Z.add state.burned (Z.of_int amount_milli)
      ; owned = Names.add keeper (item :: items) state.owned
      }
;;

let grant state ~at ~keeper ~amount_milli ~reason =
  let* () = match state.half_life with None -> Error Missing_half_life | Some _ -> Ok () in
  let* state = stamp state ~at in
  let* state = advance_keeper state ~at ~keeper in
  let current = balance state ~keeper in
  if amount_milli <= 0
  then Error (Invalid_grant { keeper; amount_milli })
  else if Grants.mem (keeper, reason) state.grants
  then Error (Duplicate_grant { keeper; reason })
  else if amount_milli > max_int - current
  then Error (Balance_overflow keeper)
  else
    Ok
      { state with
        balances = Names.add keeper (current + amount_milli) state.balances
      ; clocks = record_event ~at keeper state.clocks
      ; issued = Z.add state.issued (Z.of_int amount_milli)
      ; grants = Grants.add (keeper, reason) state.grants
      }
;;

let gift state ~at ~from_keeper ~to_keeper ~amount_milli ~reason =
  let* () = match state.half_life with None -> Error Missing_half_life | Some _ -> Ok () in
  let* state = stamp state ~at in
  let* state = advance_keeper state ~at ~keeper:from_keeper in
  let* state = advance_keeper state ~at ~keeper:to_keeper in
  let available_milli = balance state ~keeper:from_keeper in
  let current = balance state ~keeper:to_keeper in
  if amount_milli <= 0 || String.equal from_keeper to_keeper
  then Error (Invalid_gift { from_keeper; to_keeper; amount_milli })
  else if Gifts.mem (from_keeper, to_keeper, reason, amount_milli) state.gifts
  then Error (Duplicate_gift { from_keeper; to_keeper; reason })
  else if amount_milli > available_milli
  then
    Error
      (Insufficient_balance { keeper = from_keeper; available_milli; required_milli = amount_milli })
  else if amount_milli > max_int - current
  then Error (Balance_overflow to_keeper)
  else
    (* A transfer: neither issuance nor burn moves. *)
    Ok
      { state with
        balances =
          Names.add to_keeper (current + amount_milli)
            (Names.add from_keeper (available_milli - amount_milli) state.balances)
      ; clocks = state.clocks |> record_event ~at from_keeper |> record_event ~at to_keeper
      ; gifts = Gifts.add (from_keeper, to_keeper, reason, amount_milli) state.gifts
      }
;;

let gift_item state ~at ~from_keeper ~to_keeper ~item =
  let* () = match state.half_life with None -> Error Missing_half_life | Some _ -> Ok () in
  let* state = stamp state ~at in
  let* state = advance_keeper state ~at ~keeper:from_keeper in
  let* state = advance_keeper state ~at ~keeper:to_keeper in
  let from_items = owned state ~keeper:from_keeper in
  let to_items = owned state ~keeper:to_keeper in
  if not (List.mem item from_items)
  then Error (Unowned_gift { keeper = from_keeper; item })
  else if List.mem item to_items
  then Error (Already_owned { keeper = to_keeper; item })
  else
    (* A worn item comes off the giver: only the gifted item's own
       selection falls back to Default; anything else worn stays worn,
       and the receiver's look is untouched. *)
    let slot = Keeper_portrait_item.slot item in
    let from_choices =
      match Names.find_opt from_keeper state.selections with
      | None -> []
      | Some choices ->
        (match List.assoc_opt slot choices with
         | Some (Candle_event.Item worn) when worn = item -> List.remove_assoc slot choices
         | Some (Candle_event.Default | Candle_event.Item _) | None -> choices) in
    Ok
      { state with
        clocks = state.clocks |> record_event ~at from_keeper |> record_event ~at to_keeper
      ; owned =
          Names.add to_keeper (item :: to_items)
            (Names.add from_keeper (List.filter ((<>) item) from_items) state.owned)
      ; selections = Names.add from_keeper from_choices state.selections
      }
;;

let choices state ~keeper =
  match Names.find_opt keeper state.selections with Some choices -> choices | None -> []

let selection state ~keeper ~slot =
  match List.assoc_opt slot (choices state ~keeper) with Some choice -> choice | None -> Candle_event.Default

let equipment state ~keeper =
  List.fold_left (fun equipment (_, choice) -> match choice with
    | Candle_event.Default -> equipment
    | Candle_event.Item item -> Keeper_portrait_item.preview item equipment)
    (Keeper_portrait_look.equipment_of_name keeper) (choices state ~keeper)

let equip state ~keeper ~slot ~choice =
  let open Result.Syntax in
  let* () = match choice with
    | Candle_event.Default -> Ok ()
    | Candle_event.Item item when Keeper_portrait_item.slot item <> slot -> Error (Wrong_equipment_slot item)
    | Candle_event.Item item when not (List.mem item (owned state ~keeper)) -> Error (Unowned_equipment {keeper;item})
    | Candle_event.Item _ -> Ok () in
  let remaining = List.remove_assoc slot (choices state ~keeper) in
  let choices = match choice with
    | Candle_event.Default -> remaining
    | Candle_event.Item _ -> (slot, choice) :: remaining in
  Ok {state with selections = Names.add keeper choices state.selections}

let purchase ?(wear = false) state ~at ~keeper ~item ~amount_milli =
  let* state = buy_for_inventory state ~at ~keeper ~item ~amount_milli in
  if wear then equip state ~keeper ~slot:(Keeper_portrait_item.slot item) ~choice:(Candle_event.Item item)
  else Ok state

let replay_from initial events =
  List.fold_left
    (fun result (event : Candle_event.t) ->
       Result.bind result (fun state ->
         match event.body with
         | Candle_event.Half_life_set half_life -> set_half_life state ~at:event.at half_life
         | Candle_event.Paid payment -> credit state ~at:event.at payment
         | Candle_event.Equipped e -> equip state ~keeper:e.keeper ~slot:e.slot ~choice:e.choice
         | Candle_event.Purchased p ->
           purchase ~wear:p.equipped state ~at:event.at ~keeper:p.keeper ~item:p.item ~amount_milli:p.amount_milli
         | Candle_event.Granted g ->
           grant state ~at:event.at ~keeper:g.keeper ~amount_milli:g.amount_milli ~reason:g.reason
         | Candle_event.Gifted g ->
           gift state ~at:event.at ~from_keeper:g.from_keeper ~to_keeper:g.to_keeper
             ~amount_milli:g.amount_milli ~reason:g.reason
         | Candle_event.Gifted_item g ->
           gift_item state ~at:event.at ~from_keeper:g.from_keeper ~to_keeper:g.to_keeper ~item:g.item
         | Candle_event.Snapshot _
         | Candle_event.Payout_owed _
         | Candle_event.Candidates _ | Candle_event.Candidates_fenced _
         | Candle_event.Candidate_window_held _ | Candle_event.Candidate_window_released _
         | Candle_event.Unattributed _
         | Candle_event.Payout_failed _ -> Ok state))
    (Ok initial)
    events

let replay_cache_mu = Stdlib.Mutex.create ()
let replay_cache : (Candle_event.t list * t) list ref = ref []
let replay_cache_max = 8

let replay events =
  let cached =
    Stdlib.Mutex.protect replay_cache_mu (fun () ->
      List.find_map
        (fun (cached_events, state) ->
           if cached_events == events then Some state else None)
        !replay_cache)
  in
  match cached with
  | Some state -> Ok state
  | None ->
    let* state = replay_from empty events in
    Stdlib.Mutex.protect replay_cache_mu (fun () ->
      let rec take n acc = function
        | [] -> List.rev acc
        | _ when n <= 0 -> List.rev acc
        | (ce, st) :: rest ->
          if ce == events then take n acc rest
          else take (n - 1) ((ce, st) :: acc) rest
      in
      replay_cache := (events, state) :: take (replay_cache_max - 1) [] !replay_cache);
    Ok state

let of_events ~at events =
  let* state = replay events in
  let* state = stamp state ~at in
  advance_all state ~at

let decaying_balances state =
  Names.fold (fun keeper clock rows ->
    (keeper, clock.decayed_through, balance state ~keeper) :: rows) state.clocks []
  |> List.rev
;;
