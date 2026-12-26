type t = private Agent_core_sha256.t
(** The sha256 an export returns, or the sha256 a [masc:blob sha256=...]
    marker names for a stored tool result. Either is an address in the
    workspace blob store, which holds everything else about the bytes. *)

val of_blob : Tool_output.artifact_ref -> t
(** The reference an export hands out: the stored blob's own address. *)

val of_json : Yojson.Safe.t -> (t, string) result
(** Accept exactly one sha256 string: the one an export returned, or the one
    a stored blob's marker names. {!Agent_core_sha256.of_hex} decides what a
    valid address is. *)

val to_json : t -> Yojson.Safe.t
