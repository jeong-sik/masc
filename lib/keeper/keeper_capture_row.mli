(** What the rows of the two capture stores, prompt captures and provider-input
    snapshots, are made of: strict JSON fields, and text kept in the blob store
    behind a marker. *)

type fields = (string * Yojson.Safe.t) list

val exact_fields : string list -> fields -> bool
(** Whether the fields are these keys, each once, and no other. *)

val field : string -> fields -> (Yojson.Safe.t, string) result
val nonempty_string : string -> Yojson.Safe.t -> (string, string) result
(** The first argument names the value in the error. *)

val nonnegative_int : string -> Yojson.Safe.t -> (int, string) result

(** One text body: its length and its [Tool_output] marker. *)
type artifact =
  { art_bytes : int
  ; art_content_ref : string
  }

val artifact_to_json : artifact -> Yojson.Safe.t
val artifact_of_json : Yojson.Safe.t -> (artifact, string) result

type artifact_error =
  | Invalid_reference of string
  | Read_failed of string
  | Missing of string  (** The blob store holds no body of this digest. *)
  | Length_mismatch of
      { sha256 : string
      ; expected : int
      ; actual : int
      }

val artifact_error_to_string : store:string -> artifact_error -> string
(** [store] names the capture store at the start of the sentence. *)

val artifact_reference : artifact -> (Tool_output.artifact_ref, artifact_error) result
(** The marker decoded. Its length has to be the row's. *)

type reusable
(** Artifacts of the latest row, by digest and media type. *)

val reusable : artifact list -> reusable
(** One whose marker does not decode is left out. *)

val store_artifact :
  Tool_blob_store.t ->
  reusable:reusable ->
  mime:string ->
  Tool_blob_store.prepared_payload ->
  artifact * reusable
(** The reusable artifact with these bytes, or the bytes stored durably. *)

val fetch_artifact : Tool_blob_store.t -> artifact -> (string * string, artifact_error) result
(** The body's SHA-256 and its bytes. *)
