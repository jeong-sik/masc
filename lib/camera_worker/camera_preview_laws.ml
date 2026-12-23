
module Nat =
 struct
 end

type rest =
| Idle
| Stopped
| Declined
| Denied
| Cancelled
| Expired
| Unavailable
| Lost
| Unconfirmed

type holding =
| Opening
| Live
| Stopping

type state =
| Free of rest
| Requested
| Held of holding

type stage =
| Nobody of rest
| Waiting of int
| Page of holding * string * int

type preview = { revision : int; at_stage : stage }

(** val fresh : preview **)

let fresh =
  { revision = 0; at_stage = (Nobody Idle) }

(** val shown : preview -> state **)

let shown p =
  match p.at_stage with
  | Nobody last -> Free last
  | Waiting _ -> Requested
  | Page (how, _, _) -> Held how

(** val move : preview -> stage -> preview **)

let move p s =
  { revision = (Stdlib.Int.succ p.revision); at_stage = s }

(** val settle : int -> preview -> preview **)

let settle now p =
  match p.at_stage with
  | Nobody _ -> p
  | Waiting until -> if (<=) until now then move p (Nobody Expired) else p
  | Page (_, _, until) ->
    if (<=) until now then move p (Nobody Unconfirmed) else p

(** val remaining : int -> preview -> int option **)

let remaining now p =
  match p.at_stage with
  | Nobody _ -> None
  | Waiting until -> Some ((fun a b -> if a <= b then 0 else a - b) until now)
  | Page (_, _, until) ->
    Some ((fun a b -> if a <= b then 0 else a - b) until now)

type request =
| Request_preview
| Disconnect

type asked =
| Stale_row
| Asked of state

(** val up_to_date : int option -> preview -> bool **)

let up_to_date seen p =
  match seen with
  | Some r -> (=) r p.revision
  | None -> true

(** val grant : int -> int -> request -> preview -> preview **)

let grant now wait w p =
  match w with
  | Request_preview ->
    (match p.at_stage with
     | Nobody _ -> move p (Waiting ((+) now wait))
     | Waiting _ -> p
     | Page (_, _, _) -> p)
  | Disconnect ->
    (match p.at_stage with
     | Nobody _ -> p
     | Waiting _ -> move p (Nobody Cancelled)
     | Page (how, lease, until) ->
       (match how with
        | Opening -> move p (Page (Stopping, lease, until))
        | Live -> move p (Page (Stopping, lease, until))
        | Stopping -> p))

(** val ask :
    int -> int -> request -> int option -> preview -> preview * asked **)

let ask now wait w seen p =
  let p0 = settle now p in
  if up_to_date seen p0
  then let p1 = grant now wait w p0 in (p1, (Asked (shown p1)))
  else (p0, Stale_row)

type report =
| Denied_report
| Unavailable_report
| Lost_report
| Stopped_report
| Playing
| Keep

type event =
| Start of string * int * string
| Decline of string * int
| Tell of string * report

type answer =
| Refused
| Heard
| Leased of string

(** val same_page : string -> string -> int -> preview -> bool **)

let same_page own epoch seen p =
  (&&) ((=) epoch own) ((=) seen p.revision)

(** val ending : report -> rest option **)

let ending = function
| Denied_report -> Some Denied
| Unavailable_report -> Some Unavailable
| Lost_report -> Some Lost
| Stopped_report -> Some Stopped
| Playing -> None
| Keep -> None

(** val plays : report -> bool **)

let plays = function
| Denied_report -> false
| Unavailable_report -> false
| Lost_report -> false
| Stopped_report -> false
| Playing -> true
| Keep -> false

(** val told :
    int -> int -> holding -> string -> report -> preview -> preview **)

let told now patience how lease r p =
  let stay = fun how0 -> { revision = p.revision; at_stage = (Page (how0,
    lease, ((+) now patience))) }
  in
  (match ending r with
   | Some last ->
     (match how with
      | Opening -> move p (Nobody last)
      | Live -> move p (Nobody last)
      | Stopping -> move p (Nobody Stopped))
   | None ->
     (match how with
      | Opening ->
        if plays r
        then move p (Page (Live, lease, ((+) now patience)))
        else stay Opening
      | Live -> stay Live
      | Stopping -> p))

(** val hear :
    string -> int -> int -> event -> preview -> preview * answer **)

let hear own now patience e p =
  let p0 = settle now p in
  (match e with
   | Start (epoch, seen, lease) ->
     (match p0.at_stage with
      | Nobody _ ->
        if same_page own epoch seen p0
        then ((move p0 (Page (Opening, lease, ((+) now patience)))), (Leased
               lease))
        else (p0, Refused)
      | Waiting _ ->
        if same_page own epoch seen p0
        then ((move p0 (Page (Opening, lease, ((+) now patience)))), (Leased
               lease))
        else (p0, Refused)
      | Page (_, _, _) -> (p0, Refused))
   | Decline (epoch, seen) ->
     (match p0.at_stage with
      | Nobody _ -> (p0, Refused)
      | Waiting _ ->
        if same_page own epoch seen p0
        then ((move p0 (Nobody Declined)), Heard)
        else (p0, Refused)
      | Page (_, _, _) -> (p0, Refused))
   | Tell (lease, r) ->
     (match p0.at_stage with
      | Nobody _ -> (p0, Refused)
      | Waiting _ -> (p0, Refused)
      | Page (how, holder, _) ->
        if (=) lease holder
        then ((told now patience how holder r p0), Heard)
        else (p0, Refused)))

type purpose =
| Look
| Act

type caller = { path : string; host : string list; origin : string list;
                site : string list; mode : string list;
                destination : string list; user : string list }

(** val only : string -> string list -> bool **)

let only value = function
| [] -> false
| one :: rest0 -> (match rest0 with
                   | [] -> (=) one value
                   | _ :: _ -> false)

(** val followed_link : purpose -> caller -> bool **)

let followed_link why c =
  match why with
  | Look ->
    (&&)
      ((&&) ((&&) ((=) c.path "/") (only "navigate" c.mode))
        (only "document" c.destination))
      (only "?1" c.user)
  | Act -> false

(** val own_page : string -> purpose -> caller -> bool **)

let own_page server why c =
  (&&)
    (match c.origin with
     | [] -> (match why with
              | Look -> true
              | Act -> false)
     | _ :: _ -> only ((^) "http://" server) c.origin)
    (match c.site with
     | [] -> true
     | _ :: _ -> (||) (only "none" c.site) (only "same-origin" c.site))

(** val answered : string -> purpose -> caller -> bool **)

let answered server why c =
  (&&) (only server c.host)
    ((||) (followed_link why c) (own_page server why c))
