val send :
  with_current:((unit -> unit) -> unit) ->
  Http_reqd.t -> mime_type:string -> bytes:string -> unit
(** The caller checks access and revision again before the response,
    including after a thumbnail conversion yields. *)
