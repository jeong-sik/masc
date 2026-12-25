(** An address the browser of this computer can be sent to. *)

type t = private string

val of_string : string -> t option
(** The text without the blanks around it, when it starts with [http://] or
    [https://] and has no blank or control character inside. Anything else is
    [None], such as the SSH remote of a repository. *)
