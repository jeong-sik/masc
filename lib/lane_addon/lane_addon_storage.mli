(** Inline access to an operator's local sync folders via Lane host requests.
    A worker can supply a registered name and path components, never a host
    path, authority, or grant. No request or result is retained for replay. *)
type request

val request_id : request -> string
val request_of_json : Yojson.Safe.t -> (request, string) result
val request_to_json : request -> Yojson.Safe.t

(** Resolve permissions at each request. [lane] comes from the running
    operator declaration. [fits] counts the complete delivery frame, so a
    write that could not report its receipt is refused before publication. *)
val perform :
  base_path:string -> lane:Keeper_storage.lane ->
  fits:(Yojson.Safe.t -> bool) -> request -> Yojson.Safe.t
