(** The search call accepted by the Keeper, shared with the private reader
    of captured tool exchanges. Decoding never opens a memory store. *)
type source = Current | Absorbed | Dropped | History | All

val source_name : source -> string
val source_names : string list

val max_results : int
(** Maximum number of rows in one search response, including history. *)

type cursor_error = Invalid | Unsupported_scope
type intent = Lookup | Question of string

type t = private
  { query : string
  ; intent : intent
  ; limit : int
  ; source : source
  ; cursor : ((string * int) option, cursor_error) result
  }

val parse : Yojson.Safe.t -> (t, string) result
(** A question requires a nonblank search, space for both sides of a
    conflict and ordinary current claims. It cannot continue a lexical
    page. Lookup cursor errors stay separate so the caller can record
    refusals by source. *)

val current_page_cursor : revision:string -> offset:int -> string

val event_kind : t -> Keeper_memory_os_events.event_kind
(** An explicit blank query browses. Other queries retain the trimmed text. *)

type captured

val captured : input:Yojson.Safe.t -> payload:Yojson.Safe.t -> captured option
(** The caller has verified a single successful tool exchange and unique
    JSON keys. Check the normalized request, result scope and page together. *)

val ordinary_event :
  captured -> retrieval_id:string -> memory_id:string -> fact_version:string ->
  Keeper_memory_os_events.event_kind option
(** Identify a single returned ordinary row, including its actual claim bytes.
    The receipt still has to agree with this query and version. *)
