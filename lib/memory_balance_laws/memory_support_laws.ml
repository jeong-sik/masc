
(** val enabled :
    ('a1 -> 'a2 -> bool) -> ('a1 -> 'a1 list list) -> 'a2 -> 'a1 -> bool **)

let enabled member rules known key =
  Stdlib.List.exists (Stdlib.List.for_all (fun k -> member k known))
    (rules key)

(** val replay :
    ('a1 -> 'a2 -> bool) -> ('a1 -> 'a2 -> 'a2) -> ('a1 -> 'a1 list list) ->
    'a2 -> 'a1 list -> 'a2 option **)

let replay member insert rules =
  let rec replay0 known = function
  | [] -> Some known
  | key :: rest ->
    if member key known
    then replay0 known rest
    else if enabled member rules known key
         then replay0 (insert key known) rest
         else None
  in replay0

(** val certify :
    ('a1 -> 'a2 -> bool) -> ('a1 -> 'a2 -> 'a2) -> ('a1 -> 'a1 list list) ->
    'a2 -> 'a1 list -> 'a1 list -> bool **)

let certify member insert rules seeds targets order =
  match replay member insert rules seeds order with
  | Some known -> Stdlib.List.for_all (fun k -> member k known) targets
  | None -> false

module Notification =
 struct
  type update =
  | Spent
  | Wait of int
  | Fire

  (** val receive : int -> update **)

  let receive n =
    (fun z s n -> if n = 0 then z () else s (n - 1))
      (fun _ -> Spent)
      (fun rest ->
      (fun z s n -> if n = 0 then z () else s (n - 1))
        (fun _ -> Fire)
        (fun _ -> Wait rest)
        rest)
      n
 end
