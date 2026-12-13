
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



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

type alarm =
| E1
| E2
| E3
| E4
| E5
| W1
| W2
| W3

type severity =
| Ok
| Warn
| Error

type phase =
| Idle
| Asking
| Resting
| Bottom
| Stopped

type last_read =
| Fresh
| Committed
| Fault
| Lane
| Refused of bool * bool

type observation = { mode : phase; previous : last_read;
                     room_result : (bool * bool) option; has_lane : bool;
                     pending : bool; gap : bool; read_alone : bool }

type writer =
| Booting
| Retired
| Live of observation

(** val waiting : phase -> last_read -> bool -> bool **)

let waiting state last declared =
  (||) (negb declared)
    (match last with
     | Fresh -> true
     | Committed ->
       (match state with
        | Idle -> false
        | Asking -> false
        | Resting -> true
        | Bottom -> false
        | Stopped -> false)
     | Fault -> false
     | Lane -> true
     | Refused (_, _) -> true)

(** val lit : (bool -> bool -> bool -> bool) -> writer -> alarm -> bool **)

let lit e4 w a =
  match w with
  | Booting ->
    (match a with
     | E1 -> false
     | E2 -> false
     | E3 -> false
     | E4 -> false
     | E5 -> false
     | W1 -> true
     | W2 -> false
     | W3 -> false)
  | Retired -> false
  | Live sample ->
    let { mode = state; previous = last; room_result = room; has_lane =
      declared; pending = unread; gap = behind; read_alone = alone } = sample
    in
    (match a with
     | E1 ->
       (match state with
        | Idle -> false
        | Asking -> false
        | Resting -> false
        | Bottom -> false
        | Stopped -> true)
     | E2 ->
       (match state with
        | Idle -> false
        | Asking -> false
        | Resting -> false
        | Bottom -> true
        | Stopped -> false)
     | E3 ->
       (match last with
        | Fresh -> false
        | Committed -> false
        | Fault -> unread
        | Lane -> false
        | Refused (_, _) -> false)
     | E4 ->
       (match last with
        | Fresh -> false
        | Committed -> false
        | Fault -> false
        | Lane -> false
        | Refused (m, l) -> e4 unread m l)
     | E5 ->
       (match room with
        | Some p -> let (m, l) = p in (&&) m l
        | None -> false)
     | W1 -> (&&) unread (waiting state last declared)
     | W2 -> behind
     | W3 -> alone)

(** val order : alarm list **)

let order =
  E1 :: (E2 :: (E3 :: (E4 :: (E5 :: (W1 :: (W2 :: (W3 :: [])))))))

(** val alarms : (bool -> bool -> bool -> bool) -> writer -> alarm list **)

let alarms e4 w =
  filter (lit e4 w) order

(** val serious : alarm -> bool **)

let serious = function
| E1 -> true
| E2 -> true
| E3 -> true
| E4 -> true
| E5 -> true
| W1 -> false
| W2 -> false
| W3 -> false

(** val level : alarm list -> severity **)

let level row = match row with
| [] -> Ok
| _ :: _ -> if existsb serious row then Error else Warn

module Pulse =
 struct
  (** val changed :
      ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> bool **)

  let changed same seen now =
    match seen with
    | Some a -> (match now with
                 | Some b -> negb (same a b)
                 | None -> true)
    | None -> true
 end

module Completion =
 struct
  type ('a, 'x) outcome =
  | Returned of 'a
  | Threw of 'x

  type ('a, 'x) decision =
  | Send of 'a
  | Interrupt of 'x

  (** val resolve :
      ('a2 -> bool) -> (unit -> 'a1) -> ('a1, 'a2) outcome -> ('a1, 'a2)
      decision **)

  let resolve reserved failed = function
  | Returned answer -> Send answer
  | Threw x -> if reserved x then Interrupt x else Send (failed ())
 end

module Advance =
 struct
  type 'v attempt =
  | Initial
  | Checking of 'v option

  type 'v action =
  | Caught_up
  | Ask of 'v attempt
  | Rest

  (** val no_new_version :
      ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> bool **)

  let no_new_version same before now =
    match before with
    | Some a -> (match now with
                 | Some b -> same a b
                 | None -> true)
    | None -> (match now with
               | Some _ -> false
               | None -> true)

  (** val probe :
      ('a1 -> 'a1 -> bool) -> 'a1 attempt option -> 'a1 option -> bool -> 'a1
      action **)

  let probe same previous0 now = function
  | true ->
    (match previous0 with
     | Some a ->
       (match a with
        | Initial -> Ask (Checking now)
        | Checking old ->
          if no_new_version same old now then Rest else Ask (Checking now))
     | None -> Ask Initial)
  | false -> Caught_up

  (** val confirm :
      ('a1 -> 'a1 -> bool) -> 'a1 attempt option -> 'a1 option -> bool ->
      (unit -> 'a1 option) -> 'a1 action **)

  let confirm same previous0 before work after =
    match probe same previous0 before work with
    | Caught_up -> Caught_up
    | Ask why -> Ask why
    | Rest -> probe same previous0 (after ()) work

  (** val take : ('a1 -> bool) -> 'a1 list -> ('a1 * 'a1 list) option **)

  let take nonempty =
    let rec take0 = function
    | [] -> None
    | x :: rest -> if nonempty x then Some (x, rest) else take0 rest
    in take0
 end
