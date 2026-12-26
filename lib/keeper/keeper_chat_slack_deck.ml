(* See [keeper_chat_slack_deck.mli]. *)

open Keeper_chat_slack_stream
module Cards = Keeper_chat_slack_cards

type t =
  { cards : Cards.t
  ; trail : Keeper_chat_tool_trail.t
  ; mutable unsent : string list
  ; mutable carried : string list
  }

let create () =
  { cards = Cards.create ()
  ; trail = Keeper_chat_tool_trail.for_channel ()
  ; unsent = []
  ; carried = []
  }
;;

let on_event t event =
  Keeper_chat_tool_trail.on_event t.trail event;
  Cards.on_event t.cards ~trail:t.trail event
;;

let open_cards t = Cards.open_cards t.cards
let any_open t = not (List.is_empty (open_cards t))
let is_one_of ids card = List.mem (card_id card) ids

let add_ids ids cards =
  List.fold_left (fun ids card -> if is_one_of ids card then ids else card_id card :: ids) ids cards
;;

(* ------------------------------------------------------------------ *)
(* What Slack has taken *)

let not_taken t cards = t.unsent <- add_ids t.unsent cards

let taken t cards =
  let ids = List.map card_id cards in
  t.unsent <- List.filter (fun id -> not (List.mem id ids)) t.unsent
;;

let untaken t ids =
  List.filter
    (fun card -> is_one_of ids card && is_one_of t.unsent card)
    (Cards.cards t.cards)
;;

let fail_open t = not_taken t (Cards.fail_open t.cards)

(* ------------------------------------------------------------------ *)
(* From one message to the next *)

let carry t ids =
  t.carried <- List.filter (fun id -> not (List.mem id t.carried)) ids @ t.carried
;;

let carry_none t = t.carried <- []

let started_with t cards =
  carry_none t;
  taken t cards
;;

let for_fresh_message t ~also =
  let all = Cards.cards t.cards in
  let also = List.map card_id also in
  let closed =
    List.filter
      (fun card ->
         (not (card_is_open card)) && (is_one_of t.carried card || is_one_of also card))
      all
  in
  let room = max 0 (max_cards_per_message - List.length (open_cards t)) in
  let kept = List.drop (max 0 (List.length closed - room)) closed |> List.map card_id in
  List.filter (fun card -> card_is_open card || is_one_of kept card) all
;;

let for_next_message t ~also =
  if List.is_empty t.carried then open_cards t @ also else for_fresh_message t ~also
;;
