(** What a publisher says about its articles in the feed and the page head. *)

type t = {
  address : string;
  headline : string;
  published_at : float;
  expires_at : float;  (** It is no news any more. *)
}

val longest_answer : int
(** Maximum feed or article size in bytes. *)

val longest_headline : int
(** Maximum headline length in Unicode scalar values. *)

val read : Radio_reports_feeds.t -> string -> (t list, string) result
(** The articles of a feed, the newest first. An item without the address, the
    date or the headline of an article is left out. Two versions of an article
    are both given. *)

type publication = Published of string | Missing | Invalid | Ambiguous
(** [Published] keeps the first spelling of a single instant with a known
    offset. [Invalid] takes precedence over conflicting valid instants. *)

type preview = { summary : string; published : publication }

val preview : Radio_reports_feeds.publisher -> address:string -> headline:string -> string -> (preview, string) result
(** Of the article that has this page. Refused when the page is of another
    article, has another headline now, or has nothing to add to it. The
    publication date is independent of the feed date and the last edit. *)

val summary : Radio_reports_feeds.publisher -> address:string -> headline:string -> string -> (string, string) result
(** The publisher's summary from {!preview}, regardless of the date. *)
