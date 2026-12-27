(* The dashboard page a [masc dashboard] link opens once it signs a browser
   in. *)

(** A closed set: a link names one of these, never an address, so the page of
    a link cannot be made to send a signed-in browser anywhere else. *)
type t =
  | Home
  | Models
  | Patchbay

val all : t list

(** ["home"], ["models"], ["patchbay"]: the value of [--page] and of the link's query. *)
val name : t -> string

(** ["page"], the query key of {!link_path}. *)
val query_key : string

(** Where the browser goes after sign-in: ["/dashboard"] for [Home],
    ["/dashboard#/models"] for [Models], ["/dashboard#/lanes?view=patchbay"]
    for [Patchbay]. *)
val path : t -> string

(** ["/auth/local?page=<name>#<code>"]. The code stays in the fragment, which
    a browser does not send; the page is no secret and goes in the query. *)
val link_path : t -> code:string -> string

(** The page that the values of {!query_key} in one request name: [Home] when
    there is none, the page when there is one this module names, [None] when
    the one value is unknown or the key comes more than once. *)
val of_query : string list -> t option
