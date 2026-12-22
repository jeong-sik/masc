(** Mono signed 16-bit recordings. The lane holds its machine lock while
    writing and sealing samples. *)

val bits_per_sample : int
val bytes_per_sample : int
val samples : string -> int
val wav : header:(rate:int -> data_bytes:int -> bytes) -> rate:int -> string -> string

type 'clip t

val create : clip:(first_sample:int -> pcm:string -> 'clip) -> 'clip t
(** The lane supplies its own clock origin, rate and clip type. *)

val record : 'clip t -> keep:int option -> bytes -> unit
(** Append whole samples. [None] keeps all samples. [Some n] retains
    at most the newest [n] samples, dropping all for [n <= 0]. Samples
    that were dropped still advance the position. *)

val seal : 'clip t -> count:int -> 'clip
(** The first observation of a change count takes the waiting samples.
    More observations of that count reuse the same immutable clip, even
    if further samples are already waiting for the next count. *)
