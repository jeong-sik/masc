(** The [Retry-After] response header (RFC 9110 10.2.3): how long the server asks
    a client to wait. *)

type t =
  | After of int  (** Seconds from the answer, zero or more. *)
  | At of float  (** Unix seconds. *)

val parse : string -> t option
(** One value of the header, with spaces around it allowed: whole seconds, or a
    date such as [Sun, 06 Nov 1994 08:49:37 GMT]. The two older date forms of RFC
    9110 5.6.7 are not read. [None] for a date that no calendar has. *)

val of_headers : (string * string) list -> t option
(** The header, in any case of its name. [None] when it is sent twice: nothing
    says which value holds. *)

val seconds : now:float -> t -> float
(** The wait from [now]. Zero for a time that has passed. *)
