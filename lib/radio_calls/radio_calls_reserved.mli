(** One reserved call from the station process. Only the station changes
    the outbox. Neither a key nor a receipt body crosses this interface. *)

val answer : _ Eio.Time.clock -> string -> string
(** Read one JSON request and return one JSON outcome. Invalid input is
    refused before opening a key or making a request. Only an acknowledged
    delivery includes an event id. Run inside {!Masc_http_client.with_scoped_pool}. *)
