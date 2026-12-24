(** Who wrote what a live Discord read shows: RFC
    a-turn-that-read-others-text-asks-before-acting-outward §3.3. The tool
    runtime makes the request and checks the answer's shape; this module holds
    what needs no I/O. *)

val messages : Yojson.Safe.t -> Outside_text_writer.identity list
(** The writers of a page of message objects, one or more a message.
    - A message's text and files are its author's
      ({!Outside_text_writer.discord_author}). A message it quotes is read
      the same way.
    - An app writes its own embeds. An embed under an account's message is a
      preview of someone's page, and adds [Unknown_writer].
    - Reactions, forwarded copies and a thread's name come without a writer,
      and add [Unknown_writer]. *)

val member : Yojson.Safe.t -> Outside_text_writer.identity
(** The account whose names one server member object shows. *)

val members : Yojson.Safe.t -> Outside_text_writer.identity list
(** {!member} of every row of a member list. *)
