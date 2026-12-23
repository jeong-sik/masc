
module Nat :
 sig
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

val fresh : preview

val shown : preview -> state

val move : preview -> stage -> preview

val settle : int -> preview -> preview

val remaining : int -> preview -> int option

type request =
| Request_preview
| Disconnect

type asked =
| Stale_row
| Asked of state

val up_to_date : int option -> preview -> bool

val grant : int -> int -> request -> preview -> preview

val ask : int -> int -> request -> int option -> preview -> preview * asked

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

val same_page : string -> string -> int -> preview -> bool

val ending : report -> rest option

val plays : report -> bool

val told : int -> int -> holding -> string -> report -> preview -> preview

val hear : string -> int -> int -> event -> preview -> preview * answer

type purpose =
| Look
| Act

type caller = { path : string; host : string list; origin : string list;
                site : string list; mode : string list;
                destination : string list; user : string list }

val only : string -> string list -> bool

val followed_link : purpose -> caller -> bool

val own_page : string -> purpose -> caller -> bool

val answered : string -> purpose -> caller -> bool
