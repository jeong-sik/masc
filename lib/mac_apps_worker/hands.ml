open Mac_apps.Mac_port

(* Whoever is quick holds a key for a shortcut twice as long. *)
let glance = 0.05

let half_second = 0.5
let longest_to_be_told = 0.6

(* Before macOS 27.2 it tells of each one by itself, and that takes it a tenth of a second. *)
let soonest_told = 0.15

let moment = 0.03

type t = { mutable shortcut : float }  (* when a key for one was held, the last time *)
type deed = Went_somewhere | Wrote | Nothing

let create () = { shortcut = neg_infinity }

module Make (Mac : S) = struct
  let look hands (clock : Clock.t) = if Mac.holds_a_shortcut () then hands.shortcut <- clock.now ()

  let are_writing () =
    let { mouse; keys } = Mac.last_used () in
    keys < mouse

  let what_they_did hands (clock : Clock.t) ~sure ~since ~pressed_since =
    let asked = clock.now () in
    let told () =
      let { mouse; keys } = Mac.last_used () and now = clock.now () in
      if hands.shortcut >= since || now -. mouse >= pressed_since then Some Went_somewhere
      (* A press in the same half second would have been told of, too. *)
      else if now -. asked >= soonest_told && now -. keys > asked -. half_second then Some Wrote
      else None in
    match Clock.find clock ~every:moment ~most:(if sure then longest_to_be_told else 0.) told with
    | Some deed -> deed
    | None ->
      let { mouse; keys } = Mac.last_used () in
      if clock.now () -. Float.min mouse keys >= since then Wrote else Nothing
end
