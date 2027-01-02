(** What a Keeper reads: one text of at most {!most} bytes, since some clients
    cut a longer one, and pictures and files beside it. *)

module S = Mcp_protocol.Mcp_types

val most : int

(** A text that can be longer than an answer. *)
type long = {
  title : string option;  (** A line above it, when it does not stand alone. *)
  text : string;
  from : int;  (** The byte that this answer begins at. *)
  call : int -> string;  (** The call that reads on from a byte. *)
}

type part =
  | Lines of string list  (** They find room first, wherever they stand. *)
  | Long of long  (** As many whole lines as there is room for, and then where to read on. *)

type picture = {
  webp : string;
  instead : string;  (** What to say when it finds no room. *)
}

(** The host keeps it, and a Keeper copies it to wherever it works. *)
type file = {
  called : string;  (** Its path. *)
  media : string;
  bytes : string;
  instead : string;
}

type answer = { parts : part list; pictures : picture list; files : file list }

val only : part list -> answer
val lines : string list -> answer

val some : string list -> string
(** The first of these names, and how many more there are. *)

val longest_line : int
(** Of a list, in bytes. *)

val clipped : string -> string
(** For a line of a list. *)

val items : string -> string list -> from:int -> call:(int -> string) -> part list
(** A list under its title, a line each, of which the first is the item [from].
    Wherever the answer ends, the call goes on with the item that it ends in.
    Nothing when there are none. *)

val pictured : string list -> string list
(** A line that names the pictures beside the text, if there are any. *)

(** Nothing was kept or changed. *)
type refusal =
  | Wrong of string  (** Somebody can ask in another way. *)
  | Down of string
      (** Something on this machine does not work. The text says what helps: the
          same call again, another one, or the operator. *)

val for_the_operator : string
(** After what no call of a Keeper mends. *)

val only_the_operator : string -> refusal
(** [Down] for this reason, a whole sentence. A drawing that is gone can be made
    again. What somebody wrote and what went out cannot. *)

val call : string -> (string * Yojson.Safe.t) list -> string
(** A call of a tool, as a Keeper writes it. *)

val one_text : string -> string -> from:int -> call:(int -> string) -> (answer, refusal) result
(** A text under its title, from this byte on. Letters stay whole. *)

val result :
  ?id:Mcp_protocol.Jsonrpc.id -> max_reply_bytes:int -> (answer, refusal) result -> S.tool_result
(** A picture or a file that finds no room in the reply gives way to its words. *)

val observed : (Yojson.Safe.t, string) result -> S.tool_result
(** For the host. *)
