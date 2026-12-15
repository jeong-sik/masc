
(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

type status =
| Accepted
| Ready
| Running
| Completed
| Failed

type decision =
| Move
| Refresh
| Invalid
| Closed

(** val decide : status -> status -> decision **)

let decide current requested =
  match current with
  | Accepted ->
    (match requested with
     | Accepted -> Refresh
     | Ready -> Move
     | Running -> Invalid
     | Completed -> Invalid
     | Failed -> Move)
  | Ready ->
    (match requested with
     | Accepted -> Invalid
     | Ready -> Refresh
     | Running -> Move
     | Completed -> Invalid
     | Failed -> Move)
  | Running ->
    (match requested with
     | Accepted -> Invalid
     | Ready -> Move
     | Running -> Refresh
     | Completed -> Move
     | Failed -> Move)
  | Completed -> Closed
  | Failed -> Closed

(** val terminal : status -> bool **)

let terminal s =
  match decide s s with
  | Move -> false
  | Refresh -> false
  | Invalid -> false
  | Closed -> true

(** val successors : status -> status list **)

let successors s =
  filter (fun t ->
    match decide s t with
    | Move -> true
    | Refresh -> false
    | Invalid -> false
    | Closed -> false)
    (Accepted :: (Ready :: (Running :: (Completed :: (Failed :: [])))))

module Snapshot =
 struct
  (** val prefer : 'a1 option -> 'a1 option -> 'a1 option **)

  let prefer first fallback =
    match first with
    | Some value -> Some value
    | None -> fallback

  (** val owner : 'a1 -> 'a1 option -> 'a1 option -> 'a1 option **)

  let owner agent previous supplied =
    prefer supplied (prefer previous (Some agent))
 end

module Recovery =
 struct
  (** val route :
      ('a1 -> 'a1 -> bool) -> ('a1 -> bool) -> 'a1 -> 'a1 -> 'a1 option ->
      'a1 list option **)

  let route equal final ready running = function
  | Some s ->
    if final s
    then None
    else if equal s running
         then Some []
         else if equal s ready
              then Some (running :: [])
              else Some (ready :: (running :: []))
  | None -> Some (ready :: (running :: []))
 end
