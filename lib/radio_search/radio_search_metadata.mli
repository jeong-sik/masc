(** Public metadata requests. The transport has no station login and
    must refuse redirects and bound the response before returning. *)

type issue = Unanswered of string | Malformed of string

val request : string -> (string * string) list -> Radio_search_services.request

val read :
  Radio_search_services.send -> Radio_search_services.request ->
  (Radio_store.Fields.fields option, issue) result
(** A completed 404 is [Ok None]. No other failure is a missing record. *)

val decode : ('a, string) result -> ('a, issue) result
