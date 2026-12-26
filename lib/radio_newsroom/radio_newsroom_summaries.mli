(** What a publisher says about its article, for whoever has to decide about the
    lead. Nobody waits for a publisher: who asks first starts the reading of the
    page, and whoever asks later gets what came of it. *)

type t

val create :
  sw:Eio.Switch.t ->
  fetch:(Radio_reports.Feeds.publisher -> address:string -> headline:string -> (string, string) result) ->
  warn:(string -> unit) -> t
(** The pages are read as long as [sw] is on. *)

type found =
  | Checking  (** Ask again later. *)
  | Unavailable  (** The page could not be read. It is tried again a quarter of an hour later. *)
  | Summary of string

val look : t -> Radio_store.Story.kept -> now:float -> found
(** Two channels that have the same edition of an article share its page. At most
    four pages are read at once. *)

val tidy : t -> now:float -> unit
(** Forgets the pages that are out of date, and stops reading them. *)
