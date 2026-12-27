(** A folder of bytes, each named by its SHA-256: [aa/aabbcc…]. The engine
    reads and writes such folders in the same way. *)

type t

val create : string -> t
val folder : t -> string

val name : string -> string
(** The SHA-256 of these bytes, in small hex digits. *)

val put : t -> string -> (string, string) result
(** Their name, once they are on the disk. *)

val has : t -> string -> bool
(** Whether there is a file of this name. Only [get] looks into it. *)

val get : t -> string -> (string, string) result
(** Bytes that are gone, or that are not what their name says, are an [Error].
    It goes on after a word for them: "the page [is gone]". A Keeper may read it,
    so what the disk says, which names folders of this machine, is in the log. *)

val part : t -> string -> from:int -> most:int -> (string * int, string) result
(** Up to [most] bytes of a file from there on, and how many it has in all. They
    are not compared with the name, as [get] does. Whoever has all of them can. *)
