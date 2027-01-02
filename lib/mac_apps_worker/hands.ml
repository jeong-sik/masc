open Mac_apps.Mac_port

(* Whoever is quick holds a key for a shortcut twice as long. *)
let glance = 0.05

let half_second = 0.5
let longest_to_be_told = 0.6

(* Before macOS 27.2 it tells of each one by itself, and that takes it a tenth of a second. While a field hides what is
   typed it does as the later ones do. *)
let soonest_told = 0.15

let moment = 0.03

type t = {
  mutable shortcut : float;  (* when a key for one was held, the last time *)
  mutable from_afar : float;  (* when a press or a key has come so *)
}
type deed = Went_somewhere | Wrote | Nothing

let create () = { shortcut = neg_infinity; from_afar = neg_infinity }

module Make (Mac : S) = struct
  let look hands (clock : Clock.t) =
    if Mac.holds_a_shortcut () then hands.shortcut <- clock.now ();
    hands.from_afar <- Float.max hands.from_afar (clock.now () -. (Mac.last_used ()).from_afar)

  let last_shortcut hands clock =
    look hands clock;
    hands.shortcut

  let are_writing () =
    let { mouse; keys; from_afar = _ } = Mac.last_used () in
    keys < mouse

  let have_pressed_since (clock : Clock.t) since = clock.now () -. (Mac.last_used ()).mouse >= since

  let are_far_away hands clock ~since =
    look hands clock;
    hands.from_afar >= since

  let what_they_did hands (clock : Clock.t) ~sure ~since ~pressed_since ~last_shortcut =
    let asked = clock.now () in
    let last_that_counts () = Option.value last_shortcut ~default:hands.shortcut in
    (* Of the last key. What is held for a shortcut counts among the others, also as it goes up again. *)
    let wrote () =
      let at = clock.now () -. (Mac.last_used ()).keys in
      if hands.shortcut > last_that_counts () && at <= hands.shortcut +. glance then neg_infinity else at in
    let told () =
      if last_that_counts () >= since || have_pressed_since clock pressed_since then Some Went_somewhere
      (* A press in the same half second would have been told of, too. *)
      else if clock.now () -. asked >= soonest_told && wrote () > asked -. half_second then Some Wrote
      else None in
    match Clock.find clock ~every:moment ~most:(if sure then longest_to_be_told else 0.) told with
    | Some deed -> deed
    | None -> if wrote () >= since || have_pressed_since clock since then Wrote else Nothing
end
