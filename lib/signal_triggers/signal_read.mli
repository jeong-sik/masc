(** What a stream decoder makes of the bytes a caller holds from an
    offset. The Python decoders pulled bytes with [read_exact(n)] and
    raised [EOFError] when the stream ended first; here the caller keeps
    the bytes it has read and asks again once more have come. *)

type ('a, 'e) t =
  | Read of 'a * int  (** The value, and the offset just past its bytes. *)
  | Short of int
      (** The bytes end too soon. The decoder says no more until it holds
          this many bytes from the offset: what Python's [read_exact]
          calls had asked for by then. A stream that ends first is
          Python's [EOFError]. *)
  | Refused of 'e
      (** The bytes from the offset never make a value, whatever
          follows. *)
  | Bad_offset of int
      (** The offset is below 0 or past the end of the bytes: the
          caller's mistake, not the stream's. Nothing is read. *)

val from : string -> int -> (unit -> ('a, 'e) t) -> ('a, 'e) t
(** [from raw offset decode]: {!Bad_offset} when the offset is outside
    [0] to [String.length raw], [decode ()] otherwise. Every decoder
    starts here. *)
