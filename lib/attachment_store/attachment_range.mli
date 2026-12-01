(** One byte range of a request for an attachment (RFC 9110 14.1.2). The
    attachment route of an installation and the account server that relays it
    read the [Range] header with the same grammar. *)

type t = private
  | From of int  (** [bytes=<first>-]. *)
  | Between of
      { first : int
      ; last : int
      }  (** [bytes=<first>-<last>], with [last] not before [first]. *)
  | Suffix of int  (** [bytes=-<length>], a length above zero. *)

val of_header : string -> t option
(** The range that a [Range] header value asks for. [None] for another unit,
    several ranges, a number that is not ASCII digits or does not fit an [int],
    a last byte before the first one, and a suffix of zero bytes. *)

val to_header : t -> string
(** The [Range] header value that asks for the range. *)

type resolved =
  | Satisfiable of
      { start_pos : int
      ; end_pos : int
      }  (** Both positions are in the body, and [start_pos <= end_pos]. *)
  | Unsatisfiable

val resolve : total:int -> t -> resolved
(** The first and last byte that the range names in a body of [total] bytes. A
    last byte past the end is cut to the end, and a suffix longer than the body
    names the whole body. [Unsatisfiable] when the first byte is past the end or
    the body is empty. *)
