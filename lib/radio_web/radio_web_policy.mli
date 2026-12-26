(** What a browser may do with the station's pages. *)

type t

val create : apple_token:string option -> t
(** The file of the Apple Music token, when the station has one. *)

val apple_token : t -> string option
(** The token, when the file holds one and only this user can read it. The file
    is read again after a change. *)

val headers : t -> (string * string) list
(** For every answer. Apple's player is let in only with a token for it. *)
