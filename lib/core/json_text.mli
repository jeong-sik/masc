(** Writing a JSON value as text without holding the caller's domain. *)

val inline_bytes : int
(** [2048]: text this short is written where it is asked for. *)

val fits : bytes:int -> Yojson.Safe.t -> bool
(** Whether the text of a value fits in [bytes], judged from its lengths
    without writing it. It counts twice the length of every string, so it can
    say no for a text that would fit, and a string made mostly of control
    characters, which take six bytes each, can be longer than it says. It
    stops at [bytes], however large the value is. *)

val encode : name:string -> Yojson.Safe.t -> (string -> 'a) -> 'a
(** [encode ~name json f] is [f text], where [text] is [json] written out.
    Both run in place when the text {!fits} in {!inline_bytes}, and otherwise
    in one CPU job of the pool under [name], which the caller waits for. [f]
    must be safe to run on another domain. *)

val encode_to_end : name:string -> Yojson.Safe.t -> (string -> 'a) -> 'a
(** {!encode} for a caller that must have the text: a cancellation of the
    caller waits until the text is there, as it would if the caller's own
    fiber wrote it without a suspension. *)
