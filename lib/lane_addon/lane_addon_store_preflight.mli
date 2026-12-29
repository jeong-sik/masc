(** The Lane Add-on records the deploy preflight ([validate-stores]) reads
    beside {!Keeper_durable_store}, with the decoders the runtime applies to
    them.

    A Lane Add-on record the new build cannot decode is refused by its reader
    long after the deploy: a native claim whose cleanup descriptor no longer
    decodes kept its installation [failed] and refused every new start
    (#45106), and old-shape bindings failed a declaration (#44651). Reports
    name each refused file and distinguish binding recovery from a reset.

    The scan only lists directories and reads files. It takes no slot gate or
    store lock, syncs nothing, and creates, moves or writes nothing, so it can
    run while the old server is still serving the same workspace. *)

module Store : sig
  type t =
    | Bindings
    | Native_claims
    | Actions
    | Exact_requests
    | Tool_request_owners

  val all : t list
  (** Every constructor in declaration order. *)
end

(** The runtime reader that refused a record. *)
type decoder =
  | Record_read  (** {!Lane_addon_store.read_retained_record_bytes} *)
  | Json  (** The file is not JSON. *)
  | Retained_binding  (** {!Lane_addon_retained_binding.check_retained_binding} *)
  | Inventory_record  (** {!Lane_addon_inventory.check_inventory_record} *)
  | Native_lease  (** {!Native_addon_lease.inspect} *)
  | Cleanup_descriptor  (** {!Browser_addon_socket.check_retained} *)
  | Action_receipt
      (** {!Lane_addon_action.of_json}, and the receipt's own ids against the
          key it is stored under. *)
  | Exact_record
      (** {!Lane_addon_exact.check_retained_record}, with the record's proof
          link, and the record's own ids against the key it is stored under. *)
  | Exact_proof_link
      (** {!Lane_addon_exact.Retained_key.proof_path}: no retained record names
          the proof link. *)
  | Exact_slot_observation
      (** {!Lane_addon_exact_observation.request_id}, the startup sweep's read. *)
  | Exact_directory_entry
      (** {!Lane_addon_store.exact_directory_entry} or
          {!Lane_addon_store.exact_directory}: the startup sweep stops at this
          entry of an Exact record, proof link or slot observation directory,
          or at this path that should be such a directory. *)
  | Tool_request_inventory  (** {!Lane_addon_store.tool_request_owner_entry} *)
  | Tool_request_owner  (** {!Lane_addon_tool_request_owner.Published_reader.read} *)
  | Tool_request_payload  (** {!scan}'s [validate_tool_request]. *)

val decoder_name : decoder -> string

type recovery =
  | Preserve_binding
      (** Preserve the original and verify ownership before touching any
          state of that instance. A binding can be the only copy. *)
  | Fresh_state of string list
      (** Paths belonging to one reset, in order, if the operator accepts
          losing this state after resolving any binding refusals. *)

type refusal =
  { path : string
        (** The refused file; the slot directory when the lease refused a
            native claim. *)
  ; decoder : decoder
  ; detail : string  (** The decoder's own message. *)
  ; recovery : recovery
        (** For a binding, preserve the file at [path]. For an action receipt
            the fresh-state group starts with the binding of the
            instance whose folder holds it, when that binding exists, then
            that file: a receipt missing under a binding reads as a request
            the instance never took.
            For a native claim it is the slot directory, then the
            binding and observations of the instance the slot names, when that
            could be read and they exist. For a tool request owner it is the
            scope's directories that exist: owner records and request bodies.
            For an Exact record stored under its own key it is that file, its
            proof link and the slot observation files of its request, those that
            exist; that holds too when its proof link is an entry the startup
            sweep stops at. For any other Exact directory, or entry of one, the
            startup sweep stops at it is that path. *)
  }

type report =
  { rows : int
        (** Files (installation slots, for native claims) read. The Exact scan
            also counts the slot observation files it reads, the proof links
            it refuses and the directory entries it refuses. *)
  ; refusals : refusal list  (** In path order. *)
  }

val name : Store.t -> string
(** The name the preflight prints, e.g. ["lane-addon bindings"]. *)

val on_refusal : Store.t -> string
(** What the running server does with a record of this store it cannot
    decode. *)

val fresh_state_paths : refusal -> string list
(** The paths in a fresh-state group, empty for a binding refusal. *)

val recovery_step : refusal -> string
(** The preflight's recovery advice, including its label. *)

val scan :
  ?validate_tool_request:(Lane_addon_tool_request_owner.retained -> (unit, string) result) ->
  Store.t -> base_path:string -> (report, string) result
(** Read every record of the store under [base_path] with this build's
    decoders. A missing store directory is an empty store. [Error] means a
    directory exists and cannot be listed, or an Exact proof link or slot
    observation names another store root than the one below [base_path]; the
    message names both roots. [base_path] is read as given: the server
    resolves its workspace with {!Workspace_root.resolve_current}, so a caller
    resolves it the same way. The scan runs beside a live server and takes
    none of its locks: a record removed before it is read, or while it is
    checked, is absent. A dangling entry is refused. The scan does not wait
    for a writer when a pipe occupies a record path.

    Every tool request original is read with the body it names.
    [validate_tool_request] then decodes that original as its consumer does. *)

module For_testing : sig
  val scan :
    ?validate_tool_request:(Lane_addon_tool_request_owner.retained -> (unit, string) result) ->
    after_read:(string -> unit) ->
    Store.t -> base_path:string -> (report, string) result
  (** The same scan, calling [after_read] with each record's path once its
      bytes are read and before they are decoded, so a test can move a file
      at the point a running server could. The Exact scan calls it for every
      file it reads: a record, its proof link and the record again, in that
      order before the next record, each slot observation, and, after the
      declaration's proof links are listed, each record outside the reset
      groups, once more. *)
end
