
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x



module Nat =
 struct
 end

(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

(** val find : ('a1 -> bool) -> 'a1 list -> 'a1 option **)

let find f =
  let rec find0 = function
  | [] -> None
  | x :: tl -> if f x then Some x else find0 tl
  in find0

(** val free : ('a1 -> 'a1 -> bool) -> 'a1 list -> ('a1 * 'a2) -> bool **)

let free same occupied0 r =
  negb (existsb (same (fst r)) occupied0)

(** val pick :
    ('a1 -> 'a1 -> bool) -> int -> 'a1 list -> ('a1 * 'a2) list ->
    ('a1 * 'a2) option **)

let pick same slots occupied0 waiting =
  if (<) (Stdlib.List.length occupied0) slots
  then find (free same occupied0) waiting
  else None

type scope =
| Private
| Scoped

type clearance =
| Authorized
| Revoked
| Stale
| Unreadable

type delivery =
| Accepted
| Already_accepted
| Not_confirmed

type basis =
| Same_basis
| Changed_basis
| Missing_basis

type relevance =
| Current
| Historical

(** val relevance_of : basis -> relevance **)

let relevance_of = function
| Same_basis -> Current
| Changed_basis -> Historical
| Missing_basis -> Historical

type ('draft, 'receipt, 'problem) outcome =
| Proposed of 'draft
| Applied of 'draft * 'receipt
| Failed of 'problem
| Cancelled
| Uncertain of 'draft * 'problem

type ('draft, 'receipt, 'problem) phase =
| Waiting
| Running
| Stopping
| Dispatching of 'draft
| Ready of ('draft, 'receipt, 'problem) outcome
| Joined of ('draft, 'receipt, 'problem) outcome

type ('draft, 'receipt, 'problem) action =
| Start
| Stop
| Stopped
| Return of 'draft
| Dispatch of 'draft * clearance
| Confirm of 'receipt
| Reject of 'problem
| Unknown of 'problem
| Recover of 'problem
| Join of delivery

(** val occupied : ('a1, 'a2, 'a3) phase -> bool **)

let occupied = function
| Waiting -> false
| Running -> true
| Stopping -> true
| Dispatching _ -> true
| Ready _ -> false
| Joined _ -> false

(** val settled : ('a1, 'a2, 'a3) phase -> ('a1, 'a2, 'a3) outcome option **)

let settled = function
| Waiting -> None
| Running -> None
| Stopping -> None
| Dispatching _ -> None
| Ready o -> Some o
| Joined o -> Some o

(** val step :
    scope -> ('a1, 'a2, 'a3) phase -> ('a1, 'a2, 'a3) action -> ('a1, 'a2,
    'a3) phase option **)

let step mode s a =
  match s with
  | Waiting ->
    (match a with
     | Start -> Some Running
     | Stop -> Some (Ready Cancelled)
     | Stopped -> None
     | Return _ -> None
     | Dispatch (_, _) -> None
     | Confirm _ -> None
     | Reject _ -> None
     | Unknown _ -> None
     | Recover _ -> None
     | Join _ -> None)
  | Running ->
    (match a with
     | Start -> None
     | Stop -> Some Stopping
     | Stopped -> None
     | Return d -> Some (Ready (Proposed d))
     | Dispatch (d, auth) ->
       (match auth with
        | Authorized ->
          (match mode with
           | Private -> None
           | Scoped -> Some (Dispatching d))
        | Revoked -> None
        | Stale -> None
        | Unreadable -> None)
     | Confirm _ -> None
     | Reject p -> Some (Ready (Failed p))
     | Unknown _ -> None
     | Recover _ -> Some Waiting
     | Join _ -> None)
  | Stopping ->
    (match a with
     | Start -> None
     | Stop -> None
     | Stopped -> Some (Ready Cancelled)
     | Return _ -> None
     | Dispatch (_, _) -> None
     | Confirm _ -> None
     | Reject _ -> None
     | Unknown _ -> None
     | Recover _ -> Some (Ready Cancelled)
     | Join _ -> None)
  | Dispatching d ->
    (match a with
     | Start -> None
     | Stop -> None
     | Stopped -> None
     | Return _ -> None
     | Dispatch (_, _) -> None
     | Confirm r -> Some (Ready (Applied (d, r)))
     | Reject p -> Some (Ready (Failed p))
     | Unknown p -> Some (Ready (Uncertain (d, p)))
     | Recover p -> Some (Ready (Uncertain (d, p)))
     | Join _ -> None)
  | Ready o ->
    (match a with
     | Start -> None
     | Stop -> None
     | Stopped -> None
     | Return _ -> None
     | Dispatch (_, _) -> None
     | Confirm _ -> None
     | Reject _ -> None
     | Unknown _ -> None
     | Recover _ -> None
     | Join ack ->
       (match ack with
        | Accepted -> Some (Joined o)
        | Already_accepted -> Some (Joined o)
        | Not_confirmed -> None))
  | Joined _ -> None

(** val transition :
    ('a4 -> 'a4 -> bool) -> scope -> 'a4 -> 'a4 -> ('a1, 'a2, 'a3) phase ->
    ('a1, 'a2, 'a3) action -> ('a1, 'a2, 'a3) phase option **)

let transition equal mode current expected s a =
  if equal current expected then step mode s a else None

type observation =
| Unresolved
| Destination_closed

(** val quarantined : ('a1, 'a2, 'a3) phase -> observation -> bool **)

let quarantined s obs =
  match settled s with
  | Some o ->
    (match o with
     | Proposed _ -> false
     | Applied (_, _) -> false
     | Failed _ -> false
     | Cancelled -> false
     | Uncertain (_, _) ->
       (match obs with
        | Unresolved -> true
        | Destination_closed -> false))
  | None -> false

(** val schedule :
    ('a1 -> 'a1 -> bool) -> int -> 'a1 list -> 'a1 list -> ('a1 * 'a2) list
    -> ('a1 * 'a2) option **)

let schedule same slots busy holds waiting =
  pick same slots busy (filter (free same holds) waiting)

(** val replay_delivery :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> delivery **)

let replay_delivery equal expected = function
| Some seen -> if equal expected seen then Already_accepted else Not_confirmed
| None -> Not_confirmed
