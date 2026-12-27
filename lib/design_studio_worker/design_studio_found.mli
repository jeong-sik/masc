(** The places where a text says what somebody looks for, for whoever does not
    read all of it. *)

module Reply = Design_studio_reply

val answer :
  string -> string -> find:string -> from:int -> under:(int -> string option) -> call:(int -> string) -> Reply.answer
(** The lines of the text under this title that hold these words, letter for
    letter, from this byte on. Of a long line only what stands around the words.
    Each is told with the byte that reading can go on from, and with what [under]
    says of that byte. Places without room are counted, with the call for them. *)
