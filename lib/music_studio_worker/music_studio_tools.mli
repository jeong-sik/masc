(** The tools of the worker: what each takes, and whether it can change
    anything. *)

module Laws = Studio_arrangement_laws
module Request = Music_studio_request

val observe : string
val operator : string

type question = (string * Yojson.Safe.t) list
(** What the music programs are asked, as it was sent. *)

(** What a Keeper asks for. *)
type keepers =
  | Songs_shared_with_me of int  (** From this row on. *)
  | In_a_song of string * in_a_song

and in_a_song =
  | Play of question
  | Read_request of string * question  (** With the rows to go on from. *)
  | Hand_in of string * Request.phrase

type export = { name : string; does : Laws.doing; says : string; takes : keepers Music_studio_shape.t }

val exports : export list

(** What the musician asks for. *)
type musicians =
  | Studio of question
  | New_request of Request.selection
  | Look_at_request of Music_studio_arrangements.key
  | Save_phrase of Music_studio_arrangements.key
  | Let_go of Music_studio_arrangements.key
  | Requests_of of string * int
  | Note_diagnostic of Music_studio_diagnostics.entry
  | Diagnostics
  | Keepers_of of string * int
  | Share of { project : string; keeper : string; shared : bool }

val action : (Laws.doing * musicians) Music_studio_shape.t
(** The argument of {!operator}. *)

val observation : unit Music_studio_shape.t
(** The argument of {!observe}. *)

val all : Mcp_protocol.Mcp_types.tool list
