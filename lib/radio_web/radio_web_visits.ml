module Instant = Radio_store.Instant
module Laws = Radio_web_laws
module Names = Map.Make (String)
module Turns = Map.Make (Int)

(* Everybody has the turn in which they came last. *)
type visitor = { turn : int; visits : int list }
type t = { mutable names : visitor Names.t; mutable turns : string Turns.t; mutable turn : int }

let window = 60.
let most_names = 4096
let create () = { names = Names.empty; turns = Turns.empty; turn = 0 }

let nanoseconds = 1e9
let seconds mono = Int64.to_float (Mtime.to_uint64_ns (Eio.Time.Mono.now mono)) /. nanoseconds

let forget t name (visitor : visitor) =
  t.names <- Names.remove name t.names;
  t.turns <- Turns.remove visitor.turn t.turns

let make_room t =
  if Names.cardinal t.names >= most_names then
    Option.iter
      (fun (turn, name) ->
         t.names <- Names.remove name t.names;
         t.turns <- Turns.remove turn t.turns) (Turns.min_binding_opt t.turns)

let allows t ~most name ~now =
  let known = Names.find_opt name t.names in
  (match known with
   | Some visitor -> forget t name visitor
   | None -> make_room t);
  let before = Option.fold known ~none:[] ~some:(fun visitor -> visitor.visits) in
  let allowed = Laws.asks_again most (Instant.parts window) (Instant.parts now) before in
  t.turn <- t.turn + 1;
  t.names <- Names.add name { turn = t.turn; visits = Option.value allowed ~default:before } t.names;
  t.turns <- Turns.add t.turn name t.turns;
  Option.is_some allowed
