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
