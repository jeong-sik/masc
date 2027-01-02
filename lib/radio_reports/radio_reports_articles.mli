(** What a publisher says about its articles. Of a feed only the address, the
    date and the headline of an article are read, and of its page only the
    summary that the publisher wrote for others to show. *)

type t = {
  address : string;
  headline : string;
  published_at : float;
  expires_at : float;  (** It is no news any more. *)
}

val longest_answer : int
(** Maximum feed or article size in bytes. *)

val read : Radio_reports_feeds.t -> string -> (t list, string) result
(** The articles of a feed, the newest first. An item without the address, the
    date or the headline of an article is left out. Two versions of an article
    are both given. *)

val summary : Radio_reports_feeds.publisher -> address:string -> headline:string -> string -> (string, string) result
(** Of the article that has this page. Refused when the page is of another
    article, has another headline now, or has nothing to add to it. *)
