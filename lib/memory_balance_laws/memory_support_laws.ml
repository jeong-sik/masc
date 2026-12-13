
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

module Opening =
 struct
  type 'k evidence = { withdrawn : 'k list; touched : 'k list;
                       gained : 'k list; reported_premises : 'k list;
                       missing : 'k list }

  (** val withdrawn : 'a1 evidence -> 'a1 list **)

  let withdrawn e =
    e.withdrawn

  (** val touched : 'a1 evidence -> 'a1 list **)

  let touched e =
    e.touched

  (** val gained : 'a1 evidence -> 'a1 list **)

  let gained e =
    e.gained

  (** val reported_premises : 'a1 evidence -> 'a1 list **)

  let reported_premises e =
    e.reported_premises

  (** val missing : 'a1 evidence -> 'a1 list **)

  let missing e =
    e.missing

  (** val mark : ('a1 -> 'a2 -> 'a2) -> 'a2 -> 'a1 list -> 'a2 **)

  let mark op stock keys =
    (fun f keys seed -> Stdlib.List.fold_left f seed keys) (fun s k ->
      op k s) keys stock

  (** val undo :
      ('a1 -> 'a2 -> 'a2) -> ('a1 -> 'a2 -> 'a2) -> 'a2 -> 'a1 evidence -> 'a2 **)

  let undo add erase s row =
    let post = mark erase (mark add s row.reported_premises) row.missing in
    let kept = mark erase post row.gained in
    mark add (mark add kept row.touched) row.withdrawn

  (** val candidate :
      ('a1 -> 'a2 -> 'a2) -> ('a1 -> 'a2 -> 'a2) -> 'a2 -> 'a1 evidence list
      -> 'a2 **)

  let candidate add erase fallback rows =
    (fun f keys seed -> Stdlib.List.fold_left f seed keys) (undo add erase)
      rows fallback
 end
