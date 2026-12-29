(** One line from the voice service's model for conversations, which only speaks
    over a WebSocket. *)

(** An open connection. *)
type line = {
  send : string -> unit;
  hear : unit -> string option;  (** The next message. [None] when there will be no more. *)
}

type connect = url:string -> closed:(int -> unit) -> (line -> (string, string) result) -> (string, string) result
(** Opens a connection, and closes it when the function is done. An [Error] when
    it does not open or breaks. What is sent holds the key and the words, so it
    must not be logged. *)

val address : string

val ask :
  connect -> address:string -> key:string -> voice:string -> string -> heard:(unit -> unit) ->
  closed:(int -> unit) -> (string, string) result
(** The MP3 file with these words. [heard] is called when the first of it is
    there. An [Error] when the service does not say that this was all. *)
