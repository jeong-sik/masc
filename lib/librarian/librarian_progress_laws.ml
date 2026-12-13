
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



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

let waiting state last0 declared =
  (||) (negb declared)
    (match last0 with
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
    let { mode = state; previous = last0; room_result = room; has_lane =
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
       (match last0 with
        | Fresh -> false
        | Committed -> false
        | Fault -> unread
        | Lane -> false
        | Refused (_, _) -> false)
     | E4 ->
       (match last0 with
        | Fresh -> false
        | Committed -> false
        | Fault -> false
        | Lane -> false
        | Refused (m, l) -> e4 unread m l)
     | E5 ->
       (match room with
        | Some p -> let (m, l) = p in (&&) m l
        | None -> false)
     | W1 -> (&&) unread (waiting state last0 declared)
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

module Molt =
 struct
  type measurement = { current_bytes : int; threshold_bytes : int }

  (** val current_bytes : measurement -> int **)

  let current_bytes m =
    m.current_bytes

  (** val threshold_bytes : measurement -> int **)

  let threshold_bytes m =
    m.threshold_bytes

  type held = { compaction_epoch : int option; growth : measurement option }

  (** val compaction_epoch : held -> int option **)

  let compaction_epoch h =
    h.compaction_epoch

  (** val growth : held -> measurement option **)

  let growth h =
    h.growth

  (** val bottom : held **)

  let bottom =
    { compaction_epoch = None; growth = None }

  (** val vacant : held -> bool **)

  let vacant t =
    match t.compaction_epoch with
    | Some _ -> false
    | None -> (match t.growth with
               | Some _ -> false
               | None -> true)

  (** val above : measurement -> measurement -> bool **)

  let above a b =
    (||) ((<) b.current_bytes a.current_bytes)
      ((&&) ((=) a.current_bytes b.current_bytes)
        ((<=) b.threshold_bytes a.threshold_bytes))

  (** val larger : measurement -> measurement -> measurement **)

  let larger a b =
    if above a b then a else b

  (** val join_option :
      ('a1 -> 'a1 -> 'a1) -> 'a1 option -> 'a1 option -> 'a1 option **)

  let join_option combine a b =
    match a with
    | Some x -> (match b with
                 | Some y -> Some (combine x y)
                 | None -> a)
    | None -> b

  (** val join : held -> held -> held **)

  let join a b =
    { compaction_epoch =
      (join_option Stdlib.Int.max a.compaction_epoch b.compaction_epoch);
      growth = (join_option larger a.growth b.growth) }

  (** val wake : held -> held -> bool **)

  let wake before incoming =
    (&&) (vacant before) (negb (vacant incoming))

  (** val recover : held -> held -> held -> held **)

  let recover before taken published =
    join (join before taken) published

  (** val offer : held -> held -> held * bool **)

  let offer before incoming =
    ((join before incoming), (wake before incoming))
 end

module Schedule =
 struct
  type reason =
  | Epoch of int
  | Growth_request of Molt.measurement

  type 'lane plan =
  | Hold of Molt.held
  | Launch of 'lane * reason

  (** val primary : Molt.held -> reason option **)

  let primary h =
    match h.Molt.compaction_epoch with
    | Some n -> Some (Epoch n)
    | None ->
      (match h.Molt.growth with
       | Some size -> Some (Growth_request size)
       | None -> None)

  (** val trim : (Molt.measurement -> bool) -> Molt.held -> Molt.held **)

  let trim needed h =
    match h.Molt.growth with
    | Some size ->
      if needed size
      then h
      else { Molt.compaction_epoch = h.Molt.compaction_epoch; Molt.growth =
             None }
    | None -> h

  (** val schedule :
      (Molt.measurement -> bool) -> 'a1 option -> Molt.held -> 'a1 plan **)

  let schedule needed lane h =
    let active = trim needed h in
    (match lane with
     | Some l ->
       (match primary active with
        | Some why -> Launch (l, why)
        | None -> Hold active)
     | None -> Hold active)
 end

module LaneChange =
 struct
  type action =
  | Retry
  | Narrow
  | Pause

  (** val wide : bool -> bool -> action **)

  let wide replaced0 refused =
    if replaced0 then Retry else if refused then Narrow else Pause

  (** val same_lane :
      ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> bool **)

  let same_lane same old next =
    match old with
    | Some a -> (match next with
                 | Some b -> same a b
                 | None -> false)
    | None -> (match next with
               | Some _ -> false
               | None -> true)

  (** val moved : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> bool **)

  let moved same issued = function
  | Some current -> negb (same current issued)
  | None -> true

  (** val replaced :
      ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> bool -> bool **)

  let replaced same issued now empty =
    (&&) empty (moved same issued now)
 end

module Head =
 struct
  type 'l crossing =
  | Reset
  | Read_or_skip
  | Skipped_large of 'l

  (** val last : 'a1 -> ('a2 -> 'a1) -> 'a2 crossing -> 'a1 option **)

  let last committed lane = function
  | Reset -> None
  | Read_or_skip -> Some committed
  | Skipped_large report -> Some (lane report)

  (** val retain :
      ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> bool **)

  let retain same stopped predecessor =
    match stopped with
    | Some x -> (match predecessor with
                 | Some y -> same x y
                 | None -> false)
    | None -> false
 end

module Handoff =
 struct
  type slot =
  | Receiving of Molt.held
  | Sealed of Molt.held

  (** val send : slot -> Molt.held -> (slot * bool) option **)

  let send s incoming =
    match s with
    | Receiving q ->
      Some ((Receiving (Molt.join q incoming)), (Molt.wake q incoming))
    | Sealed _ -> None

  (** val take : slot -> slot * Molt.held **)

  let take s = match s with
  | Receiving q -> ((Receiving Molt.bottom), q)
  | Sealed _ -> (s, Molt.bottom)

  (** val seal : Molt.held -> slot -> slot **)

  let seal pending0 s = match s with
  | Receiving q -> Sealed (Molt.join pending0 q)
  | Sealed _ -> s

  (** val carry : slot -> Molt.held **)

  let carry = function
  | Receiving _ -> Molt.bottom
  | Sealed h -> h

  (** val seed : Molt.held -> slot * bool **)

  let seed h =
    ((Receiving h), (negb (Molt.vacant h)))
 end

module Dispatch =
 struct
  type phase =
  | Before_follow
  | Followed

  (** val pending :
      phase -> Molt.held -> Molt.held -> Molt.held -> Molt.held **)

  let pending phase0 before taken published =
    match phase0 with
    | Before_follow -> Molt.recover before taken published
    | Followed -> published
 end
