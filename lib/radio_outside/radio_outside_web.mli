(** One request to somebody else. *)

type reply = { status : int; headers : (string * string) list; body : string }

val station : string
(** What the one that asks calls itself, in the [User-Agent] of each request. *)

type send = seconds:float -> most:int -> Radio_search.Services.request -> (reply, string) result

val send : _ Eio.Time.clock -> send
(** Follows no redirect. [Error] when there was no whole reply after so many
    seconds, or one of more than [most] bytes, and it tells nothing of the
    request's headers. Runs in {!Masc_http_client.with_scoped_pool}. *)

val header : string -> reply -> string option
(** Capital and small letters are the same in its name. *)

val search : send -> Radio_search.Services.send
(** For a search, which a person waits for. *)

val metadata : send -> Radio_search.Services.send
(** For the metadata reader's JSON documents. Reject forms
    and caller-provided headers before sending. The station transport
    supplies its own User-Agent. *)

val picture : _ Eio.Time.clock -> Radio_search.Research.fetch_picture
(** Request a public picture without credentials. Preserve the HTTP
    status of an oversized body for the station's collection decision. *)
