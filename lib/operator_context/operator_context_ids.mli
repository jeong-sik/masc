(** The names that tie a report to a device, a dashboard tab and one of the
    tab's observer connections. *)

(** A device the operator registered. The server makes the id and the
    browser keeps it. *)
module Device_id : sig
  type t

  val generate : unit -> t
  (** A random version 4 UUID from a non-cryptographic generator. An id is
      not a secret and grants nothing: who may use a device is decided by its
      account. *)

  val of_string : string -> t option
  (** [None] unless a lowercase UUID: 8-4-4-4-12 hex digits. *)

  val to_string : t -> string
  val equal : t -> t -> bool
  val compare : t -> t -> int

  module Map : Map.S with type key = t
end

(** A dashboard tab. The browser makes it with [crypto.randomUUID()] when the
    page opens and keeps it in memory only. The server reads its shape, never
    its meaning. *)
module Tab_id : sig
  type t

  val of_string : string -> t option
  (** [None] unless a lowercase UUID. *)

  val to_string : t -> string
  val equal : t -> t -> bool
  val compare : t -> t -> int

  module Map : Map.S with type key = t
end

(** One observer connection. The server makes a new one for each connection,
    so a tab that reconnects holds two until the old one's close is seen. *)
module Stream_token : sig
  type t

  val fresh : unit -> t
  (** Never the same twice in one server process. *)

  val equal : t -> t -> bool
  val compare : t -> t -> int

  module Set : Set.S with type elt = t
end

(** A tab's report number. Each tab counts its own reports from 1, in memory.
    It is not a clock. *)
module Report_seq : sig
  type t

  val of_int : int -> t option
  (** [None] below 1. *)

  val to_int : t -> int
  val compare : t -> t -> int
end
