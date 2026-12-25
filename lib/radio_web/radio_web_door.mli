(** Whose requests the station answers. *)

type t

val create : origin:string -> local:bool -> (t, string) result
(** [origin] is what a browser calls the station's page: [http] or [https], a
    name and perhaps a port. A page only for this computer is answered under
    every name of this computer. *)

val refuses : t -> (string * string) list -> Radio_web_laws.refusal option
(** Of the headers of any request. *)

val refuses_to_change : t -> (string * string) list -> Radio_web_laws.refusal option
(** Of the headers of one that changes something. *)

val client : t -> behind_cloudflare:bool -> peer:string -> (string * string) list -> string
(** Whom the limits count. Cloudflare names the listener's address; nobody else
    is believed, and nobody is on a page only for this computer. *)
