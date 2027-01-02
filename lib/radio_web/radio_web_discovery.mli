(** Public discovery. No catalogue writes, recording jobs or request submissions. *)

val longest_words : int
val longest_link_text : int
val longest_caption : int
val searches_a_minute : int
val most_searching : int
val request_bytes : int

type answer = Items of Yojson.Safe.t list | Tracks of Yojson.Safe.t list | No_answer | Invalid_limit | Invalid_encoding

val catalogue :
  skipped:(int -> unit) -> Radio_store.Database.t -> text:string -> limit:string option -> (answer, string) result
(** [Tracks] lists individual recordings, newest first on a blank query.
    No lookup by URL, recording registration, service access or name deduplication. *)

val find :
  skipped:(int -> unit) -> Radio_store.Database.t -> Radio_search.Public.access -> country:string ->
  text:string -> limit:string option -> (answer, string) result
(** Keep a partial answer. A service failure is visible only when no song can be shown. *)

val version : int
val protocol : Yojson.Safe.t

type notice = Invalid_request | Invalid_country | Catalogue_read | Skipped of int

val exchange : report:(notice -> unit) -> Radio_store.Database.t -> Radio_search.Services.t -> string -> Yojson.Safe.t
(** One private frame from the station. The station supplies its own network
    policy and country. A listener supplies only the text and the page size.
    [report] receives a failure stage or a count of unreadable records,
    never the request, recording names or database error. *)
