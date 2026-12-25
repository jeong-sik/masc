(** Frame-bounded delivery of a host result, with durable request-bound recovery. *)
val arguments_bytes : Yojson.Safe.t -> int
(** The size the worker frame bounds: an arguments object the
    host sends, as compact JSON bytes. The package's [max_reply_bytes] is the
    largest value a worker connection accepts. *)
type holder =
  | Installation of string
      (** A package that keeps its state across workers. Its canonical
          installation identity holds the result, so the worker that replaces
          this one, after a server restart for example, reads the rest of it. *)
  | Instance of string
      (** A package that starts empty. A later worker may use the same request
          id for another request, so only this instance holds the result. *)
type owner = { holder : holder; authority : Yojson.Safe.t }
type error = Refused of string | Storage_failed of string
val restore :
  store:Lane_addon_store.t -> owner:owner -> request:Lane_addon_host_request.t ->
  max_bytes:int -> (Yojson.Safe.t option, error) result
(** Recover retained original-result arguments before trying its source again.
    Continuations and shared storage requests have no retained result link. *)
val arguments :
  store:Lane_addon_store.t -> owner:owner -> request:Lane_addon_host_request.t ->
  max_bytes:int -> result:Yojson.Safe.t -> (Yojson.Safe.t, error) result
(** Small results are delivered inline. Larger results are retained before any
    reference is advertised, together with exact request and current authority.
    A repeated original request reuses its first retained result; another request
    with the same ID cannot replace that link. Record cursors remain available.
    Shared storage always replies inline to avoid retaining private bytes
    or restoring an earlier grant's result. *)
val read :
  store:Lane_addon_store.t -> owner:owner -> request_id:string ->
  original_request_id:string -> source_id:string option -> sha256:Agent_core_sha256.t ->
  offset:int -> max_bytes:int -> (Yojson.Safe.t, error) result
(** Answer a read_result with a base64 slice of the original result JSON. Every
    reply fits the full result-arguments frame. Current authority, original
    request/source and advertised digest must match the retained link. Storage
    Unchanged retained files use bounded range reads. If identical bytes were
    republished, the host revalidates the full digest once and durably refreshes
    its file snapshot. Storage failures never advertise unretained bytes. *)
