(** The Linux helper returns opaque channel tickets scoped to a live VMM generation.
    Only the local server may resolve them to tool and Task context. The HTTP view
    never carries the tickets. *)
val project :
  base_path:string ->
  endpoint:Exec_ssh_endpoint.t option ->
  Yojson.Safe.t -> Yojson.Safe.t
