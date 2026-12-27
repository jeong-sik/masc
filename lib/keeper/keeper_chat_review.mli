(** What a reviewer may read before an answer is released. The adapter keeps
    the wire payload and file data. *)

type destination = private Public of string | Private

val destination : string -> destination
(** Public web destinations retain their path and ordinary parameters.
    Credentials, signed values and private resource paths stay out. A value that
    the message still carries is shown as [[credential]]: one with the shape of a
    secret, also when only the decoded link shows it, one behind a parameter with
    a name like [token], and a user name. A value that the message's own cleaner
    takes out is [[REDACTED]], and one it already took out stays so. *)

type block =
  | Link of { destination : destination; title : string; description : string option }
  | Image of { destination : destination; caption : string option }
  | Audio of { message_text : string }

type part =
  | Block of block
  | Layout of Yojson.Safe.t
      (** A Slack block or a Discord component as it goes out, so that no text
          in it, a link's label or a covered line, is left out. *)
  | Embed of
      { link : destination option
      ; image : destination option
      ; title : string
      ; description : string option
      ; fields : (string * string) list
      }
  | File of
      { name : string option
      ; title : string option
      ; media_type : string
      ; bytes : int
      ; stand_in : block option
      }
  | Unavailable

type restart = New_run | New_attempt

val retained_refs : restart -> string list -> string list
(** A run owns its private file references. A new attempt in that run can
    mention a previous file even though it cannot send the previous payload. *)

val hide_refs : string list -> string -> string
(** Hide the references observed in this delivery, including a playback
    token repeated outside its URL. *)

val map_block : (string -> string) -> block -> block
val text : string -> string
(** Show public destinations and labels in requests and drafts while hiding
    private resources, stored file identifiers and credentials. *)

val draft : private_refs:string list -> text:string -> parts:part list -> string
