(** Opaque tool I/O fingerprints. Typed JSON input is canonicalized by field
    order. Output identity is the tool's verified answer. Equal fingerprints
    identify equal answers; they do not prove that the application made no
    progress or authorize stopping a turn. *)

type io_fingerprints =
  { input_fingerprint : Agent_core_sha256.t
  ; output_fingerprint : Agent_core_sha256.t
  }

(** Stored semantic declarations require [base_path] and are recomputed from
    integrity-checked owned blob bytes on each call. Failure keeps blob identity. *)
val digest_tool_io :
  ?base_path:string ->
  tool_name:string ->
  input:Yojson.Safe.t ->
  output_text:string ->
  unit -> io_fingerprints option
