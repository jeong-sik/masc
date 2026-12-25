open Masc_tui_core
open Masc_tui_keymap

type request =
  | Tool_approval of string
  | Gate of string
  | Question of string

let equal_request a b =
  match a, b with
  | Tool_approval a, Tool_approval b | Gate a, Gate b | Question a, Question b ->
      String.equal a b
  | Tool_approval _, (Gate _ | Question _)
  | Gate _, (Tool_approval _ | Question _)
  | Question _, (Tool_approval _ | Gate _) ->
      false

type front = {
  request : request;
  window_page : int option;
}

let equal_front a b =
  equal_request a.request b.request
  && Option.equal Int.equal a.window_page b.window_page

type hand =
  | Key of Keymap.Input.key_event
  | Other_input
  | Nobody

type t =
  | Released
  | Holding of {
      front : front;
      moved_with : Keymap.Input.key_event option;
      until : Clock.Mono.t;
    }

let released = Released

let equal a b =
  match a, b with
  | Released, Released -> true
  | Holding a, Holding b ->
      equal_front a.front b.front
      && Option.equal Keymap.Input.equal_key_event a.moved_with b.moved_with
      && Clock.Mono.equal a.until b.until
  | Released, Holding _ | Holding _, Released -> false

let first_pause_s = 1.2
let next_pause_s = 0.5

let is_held ~moved_with hand =
  match moved_with, hand with
  | _, Nobody -> false
  | None, (Key _ | Other_input) -> true
  | Some moved_with, Key pressed ->
      Keymap.Input.equal_key_event moved_with pressed
  | Some _, Other_input -> false

let refuse ~now ~answered ~picked t hand =
  match t with
  | Released -> None
  | Holding { front; moved_with; until } ->
      let picks_unread =
        Option.is_some moved_with
        && Option.equal equal_front (Some front) picked
      in
      if
        Clock.Mono.compare now until < 0
        && is_held ~moved_with hand
        && (picks_unread
            || List.exists (equal_request front.request) answered)
      then
        let quiet = Clock.Mono.after_s now next_pause_s in
        Some
          (Holding { front; moved_with; until = Clock.Mono.max until quiet })
      else None

let settle ~now ~answered ~before ~after t hand =
  match after with
  | Some front when not (Option.equal equal_front before after) -> (
      let hold moved_with =
        let until = Clock.Mono.after_s now first_pause_s in
        Holding { front; moved_with; until }
      in
      match hand, answered with
      | Nobody, _ | (Key _ | Other_input), _ :: _ -> hold None
      | Key key, [] -> hold (Some key)
      | Other_input, [] -> Released)
  | Some _ | None -> (
      match t, hand with
      | Holding { moved_with = Some moved_with; _ }, Key pressed
        when not (Keymap.Input.equal_key_event moved_with pressed) ->
          (* Another key came in between, so [moved_with] is no longer down. *)
          Released
      | (Released | Holding _), (Key _ | Other_input | Nobody) -> t)
