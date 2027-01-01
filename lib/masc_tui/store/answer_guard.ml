open Masc_tui_core
open Masc_tui_keymap

type ask_owner = Keeper of string | Installation of string

let compare_ask_owner a b =
  match a, b with
  | Keeper left, Keeper right | Installation left, Installation right ->
      String.compare left right
  | Keeper _, Installation _ -> -1
  | Installation _, Keeper _ -> 1

type request =
  | Tool_approval of { keeper : string; tool_call_id : string; approval_id : string }
  | Gate of string
  | Question of { owner : ask_owner; ask_id : string }
  | Verification of string
  | Goal of string

let equal_request a b =
  match a, b with
  | Tool_approval a, Tool_approval b ->
      String.equal a.keeper b.keeper
      && String.equal a.tool_call_id b.tool_call_id
      && String.equal a.approval_id b.approval_id
  | Gate a, Gate b
  | Verification a, Verification b
  | Goal a, Goal b ->
      String.equal a b
  | Question a, Question b ->
      String.equal a.ask_id b.ask_id && compare_ask_owner a.owner b.owner = 0
  | ( (Tool_approval _ | Gate _ | Question _ | Verification _ | Goal _)
    , (Tool_approval _ | Gate _ | Question _ | Verification _ | Goal _) ) ->
      false

type answer = {
  request : request;
  question : int option;
  opened : bool;
}

(* How the request came into view does not make it another answer. *)
let same_answer a b =
  equal_request a.request b.request
  && Option.equal Int.equal a.question b.question

type fast_target =
  | Row of request option
  | Strip of request option

type in_front = {
  fast : fast_target;
  verification : request option;
}

let requests in_front =
  let fast = match in_front.fast with Row request | Strip request -> request in
  Option.to_list fast @ Option.to_list in_front.verification

type hand =
  | Key of Keymap.Input.key_event
  | Click
  | Other

(* The last press that did something, while its key may still be down. *)
type spent = {
  key : Keymap.Input.key_event;
  gave : answer list;
  until : Clock.Mono.t;
}

(* A request that came up by itself. *)
type unread = {
  request : request;
  until : Clock.Mono.t;
}

type t = {
  spent : spent option;
  unread : unread list;
}

let start = { spent = None; unread = [] }

let equal_spent (a : spent) (b : spent) =
  Keymap.Input.equal_key_event a.key b.key
  && List.equal same_answer a.gave b.gave
  && Clock.Mono.equal a.until b.until

let equal_unread (a : unread) (b : unread) =
  equal_request a.request b.request && Clock.Mono.equal a.until b.until

let equal a b =
  Option.equal equal_spent a.spent b.spent
  && List.equal equal_unread a.unread b.unread

let first_pause_s = 1.2
let next_pause_s = 0.5
let before_end ~now until = Clock.Mono.compare now until < 0

let prolong ~now until =
  Clock.Mono.max until (Clock.Mono.after_s now next_pause_s)

let still_down ~now hand t =
  match hand, t.spent with
  | Key key, Some spent
    when Keymap.Input.equal_key_event key spent.key
         && before_end ~now spent.until ->
      Some spent
  | (Key _ | Click | Other), (Some _ | None) -> None

let is_unread ~now t (answer : answer) =
  (not answer.opened)
  && List.exists
       (fun (unread : unread) ->
         equal_request unread.request answer.request
         && before_end ~now unread.until)
       t.unread

let refuses ~now hand answers t =
  match hand with
  | Other -> false
  | Key _ | Click ->
      List.exists (is_unread ~now t) answers
      || Option.fold ~none:false
           ~some:(fun spent ->
             List.exists
               (fun answer -> not (List.exists (same_answer answer) spent.gave))
               answers)
           (still_down ~now hand t)

let refused ~now hand answers t =
  let spent =
    match still_down ~now hand t with
    | Some spent -> Some { spent with until = prolong ~now spent.until }
    | None -> t.spent
  in
  let unread =
    List.map
      (fun (unread : unread) ->
        if
          List.exists
            (fun (answer : answer) -> equal_request answer.request unread.request)
            answers
        then { unread with until = prolong ~now unread.until }
        else unread)
      t.unread
  in
  { spent; unread }

let spent_after ~now hand ~did_something answers t =
  match hand, still_down ~now hand t with
  | Key _, Some spent when did_something ->
      (* It gave nothing new, or it would have been refused. *)
      Some { spent with until = prolong ~now spent.until }
  | Key key, None when did_something ->
      Some { key; gave = answers; until = Clock.Mono.after_s now first_pause_s }
  | Click, _ -> None
  | (Key _ | Other), _ -> t.spent

(* A key or a click that moves the selection inside a list goes to the row that is
   then selected. A row that takes the place of an answered one, or that another
   screen shows, was not selected by the operator. *)
let went_to hand answers ~before ~after =
  match hand, answers with
  | (Key _ | Click), [] ->
      let row =
        match before.fast, after.fast with
        | Row _, Row row -> row
        | (Row _ | Strip _), (Row _ | Strip _) -> None
      in
      let verification =
        match before.verification with
        | Some _ -> after.verification
        | None -> None
      in
      Option.to_list row @ Option.to_list verification
  | (Key _ | Click), _ :: _ | Other, _ -> []

let unread_after ~now hand answers ~before ~after t =
  let went_to = went_to hand answers ~before ~after in
  let is request other = equal_request request other in
  List.filter_map
    (fun request ->
      if List.exists (is request) (requests before) then
        List.find_opt (fun (unread : unread) -> is request unread.request) t.unread
      else if List.exists (is request) went_to then None
      else Some { request; until = Clock.Mono.after_s now first_pause_s })
    (requests after)

let taken ~now hand ~did_something answers ~before ~after t =
  {
    spent = spent_after ~now hand ~did_something answers t;
    unread = unread_after ~now hand answers ~before ~after t;
  }
