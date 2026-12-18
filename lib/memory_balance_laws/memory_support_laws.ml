
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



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

module Frontier =
 struct
  (** val external_root : ('a1 -> bool) -> ('a1 -> bool) -> 'a1 -> bool **)

  let external_root held recheck key =
    (&&) (held key) (negb (recheck key))
 end

module Seen =
 struct
  type 't limit =
  | Exact of 't
  | At_most of 't

  (** val accepts :
      ('a1 -> 'a1 -> bool) -> 'a1 limit option -> 'a1 -> bool **)

  let accepts le bound value =
    match bound with
    | Some y ->
      (match y with
       | Exact k -> (&&) (le value k) (le k value)
       | At_most k -> le value k)
    | None -> false

  (** val touch : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> 'a1 **)

  let touch le previous stamp =
    if le previous stamp then stamp else previous

  (** val rewind :
      ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 limit -> 'a1 limit option **)

  let rewind le stamp = function
  | Exact last ->
    if le stamp last
    then Some (if le last stamp then At_most last else Exact last)
    else None
  | At_most last -> if le stamp last then Some (At_most last) else None
 end

module Witness =
 struct
  (** val prior : 'a1 -> 'a1 option -> 'a1 **)

  let prior latest = function
  | Some value -> value
  | None -> latest

  (** val restore :
      ('a1 -> 'a1 -> bool) -> ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> 'a1
      option -> 'a1 Seen.limit option **)

  let restore le same stamp latest recorded =
    let earlier = prior latest recorded in
    if same (Seen.touch le earlier stamp) latest
    then Some (Seen.Exact earlier)
    else None
 end

module Missing =
 struct
  (** val mark : ('a1 -> 'a2 -> 'a2) -> ('a1 -> bool) -> 'a2 -> 'a1 -> 'a2 **)

  let mark put held s p =
    if held p then s else put p s

  (** val collect :
      ('a1 -> 'a2 -> 'a2) -> ('a1 -> bool) -> ('a3 -> 'a1 list) -> 'a2 -> 'a3
      list -> 'a2 **)

  let collect put held premises empty rules =
    (fun f keys seed -> Stdlib.List.fold_left f seed keys) (fun s d ->
      (fun f keys seed -> Stdlib.List.fold_left f seed keys) (mark put held)
        (premises d) s)
      rules empty
 end
