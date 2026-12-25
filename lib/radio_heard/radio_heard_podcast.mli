(** The feed of a podcast, which its publisher writes. *)

type episode = {
  guid : string;  (** What the publisher tells its episodes apart by. *)
  title : string option;
  aired_at : int option;
  sound : string;  (** An [https] address. Nobody has looked yet where it leads. *)
}

val newest : now:int -> string -> (episode, string) result
(** The episode with the latest date that has come, and of a feed without dates
    the first. Of a feed with some dates an episode without one is passed over:
    it is often an advertisement for the programme. [Error] when it has no
    [guid] or no [https] address, and when any date of the feed cannot be read,
    because that one may be the newest: an older one is not taken in its place.

    It reads the whole feed without a pause. That takes about half a second for
    a feed of some megabytes, and much longer for one that was made to be slow.
    A program that has to answer others meanwhile calls it in another domain. *)
