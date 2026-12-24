(** What a call to a service worked on, read from the call's own arguments
    (docs/rfc/RFC-connector-activity-is-read-as-posts-and-threads.md §3.3).

    A service declaration says which arguments name the thing, in its optional
    [[[works_on]]] tables. Two calls that name the same thing are about one
    piece of work, whichever turn made them. Nothing here knows a service. *)

type declared
(** One [[[works_on]]] table. *)

type refusal = { field : string; expected : string }
(** The key of the table that cannot be read as it is written, and what it has
    to be. {!Keeper_oauth_provider} makes it an error of the declaration. *)

val declare :
  label:string -> id:string -> url:string option -> opaque:bool -> (declared, refusal) result
(** [id] and [url] are texts with the names of arguments in braces, such as
    ["{owner}/{repo}#{pullNumber}"]. Every brace opens a name or closes the one
    before it, and a name is not empty. [id] holds at least one name. [url] is an
    [https://] address and holds no name that [id] does not. Its host is written
    out, up to the [/] after it: a link under this label never goes to a host an
    argument chose. *)

type t = {
  label : string;  (** What kind of thing it is, for a person. *)
  id : string;
      (** Names the thing among those of one service that share its label. *)
  url : string option;  (** The service's own page for it. *)
  opaque : bool;  (** [id] says nothing to a person, so a screen shows the label alone. *)
}

val of_arguments : declared list -> Yojson.Safe.t -> t list
(** What a call with these arguments worked on, in declaration order. A table
    applies only when every name of its [id] is an argument that holds a whole
    number, or a text that is not blank and has no control character. A value
    goes into [id] as it is and into [url] percent-encoded. Arguments that are
    not an object name nothing. *)
