(** SHA-256 that answers stop-the-world requests while it hashes.

    The incremental interface keeps Digestif contexts. String and bytes
    operations give the runtime a chance to handle pending work between
    slices of at most {!slice_bytes} bytes. *)

type t = Digestif.SHA256.t
type ctx = Digestif.SHA256.ctx

val digest_size : int

val slice_bytes : int
(** Maximum number of input bytes per update on the OCaml heap. *)

val empty : ctx
val init : unit -> ctx
val get : ctx -> t

type bigstring = Digestif.bigstring

val feed_bigstring : ctx -> ?off:int -> ?len:int -> bigstring -> ctx
(** [Digestif.SHA256.feed_bigstring] unchanged: digestif releases the runtime
    around the bigstring hash ([caml_enter_blocking_section]), so it does not
    hold a stop-the-world request whatever its length. *)

val feed_string : ctx -> ?off:int -> ?len:int -> string -> ctx
(** Same result as [Digestif.SHA256.feed_string]; raises [Invalid_argument]
    when [off] and [len] do not name a range of the string. *)

val feed_bytes : ctx -> ?off:int -> ?len:int -> bytes -> ctx
(** Same result as [Digestif.SHA256.feed_bytes], with the same range check. *)

val digest_string : ?off:int -> ?len:int -> string -> t
(** Hash the selected range, with the same bounds and digest as
    [get (feed_string empty ?off ?len s)]. On Apple platforms CommonCrypto
    hashes the range in bounded slices. Other platforms use Digestif. *)

val digesti_string : ((string -> unit) -> unit) -> t
val equal : t -> t -> bool

val compare : t -> t -> int
(** The order of the bytes, which is also the order of {!to_hex}. *)

val to_hex : t -> string

val hex : string -> string
(** The lowercase hex digest of a whole string. *)

type hex_error =
  | Hex_length of int  (** The length of the text. *)
  | Hex_character of { index : int; found : char }

val of_hex : string -> (t, hex_error) result
(** Reads a digest as {!to_hex} writes it: 64 lowercase hexadecimal characters
    and nothing else. Capitals and blanks are refused, so one digest has one
    spelling in a file name, a key and a stored record. *)

val hex_error_to_string : hex_error -> string
val consistent_of_hex_opt : string -> t option
val to_raw_string : t -> string
