(** The feed of a podcast, which its publisher writes. *)

type episode = {
  guid : string;  (** What the publisher tells its episodes apart by. *)
  title : string option;
  aired_at : int option;
  sound : string;  (** An [https] address. Nobody has looked yet where it leads. *)
}

val newest : string -> (episode, string) result
(** The episode with the latest date. Of a feed without a date that can be read,
    the first. [Error] when it has no [guid] or no [https] address: an older one
    is not taken in its place. *)
