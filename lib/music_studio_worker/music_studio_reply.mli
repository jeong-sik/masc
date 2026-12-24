(** How the worker answers a call. Whether a call is said to be done, to have
    changed nothing or to be in doubt is {!Studio_arrangement_laws.told}. *)

module Laws = Studio_arrangement_laws
module Pages = Music_studio_pages

type code =
  | Conflict
  | Forbidden
  | Invalid
  | Missing
  | Unavailable
  | Named of string  (** Another word of the music programs. *)

val code_of_text : string -> code

type why = { code : code; message : string }

(** What came of a call. *)
type heard =
  | Did of Pages.t
  | Did_not of why
  | Unsure of why  (** The music programs say that they cannot tell. *)
  | No_word of why  (** No answer came, or none that can be read. *)

val did_not : code -> string -> heard

val only_asked : heard -> heard
(** For a question on the way to a change: when it is not answered, nothing was
    changed. *)

type port =
  | To_the_operator
  | To_a_keeper  (** Has the answer as text, too. *)

type t = Mcp_protocol.Mcp_types.tool_result

val tell : ?id:Mcp_protocol.Jsonrpc.id -> max_reply_bytes:int -> port -> Laws.doing -> heard -> t
(** The reply. Of a list it shows as many rows as fit. *)

val observed : Yojson.Safe.t -> t
val refused : string -> t

val a_keeper_can_read : max_reply_bytes:int -> Pages.t -> bool
(** Whether a Keeper can read all of it, page by page, when every list in it is
    whole. *)
