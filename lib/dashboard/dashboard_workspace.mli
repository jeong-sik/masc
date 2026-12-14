(** Both the timeline and mentions inbox use the selected rows. With
    [posted_only], the limit counts only posts with a recorded origin. *)
val json :
  config:Workspace.config -> ?me:string -> ?posted_only:bool -> limit:int -> unit -> Yojson.Safe.t

(** The HTTP read prepares the projection and its encodings in one cache fill. *)
val payload :
  config:Workspace.config -> ?me:string -> ?posted_only:bool -> limit:int -> ttl:float ->
  unit -> Dashboard_cache.cached_payload

(** Drop every reader, limit and filter variant for just this workspace. *)
val invalidate : Workspace.config -> unit
