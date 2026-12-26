(** Who may read an installation, and the checks that a caller is one of them. *)

type visibility = Shared | Operator_only | Keeper_only of string

val visibility_to_json : visibility -> Yojson.Safe.t

val narrow_by_records : binding:Yojson.Safe.t -> visibility -> (visibility, string) result
(** Installations with record grants are visible only to the operator. *)

val recorded_visibility : (string * Yojson.Safe.t) list -> (visibility, string) result
(** For a broadcast that already froze the binding's visibility. *)

val visibility_of_fields : (string * Yojson.Safe.t) list -> (visibility, string) result

val can_read : Lane_addon_sources.access -> visibility -> bool

val require_read : Lane_addon_sources.access -> visibility -> (unit, string) result

val refused : Keeper_access.refusal -> Lane_addon_operation.error
(** The refusal of a Keeper-access judgment, as the error of an operation. *)

val require_visibility_for_caller :
  access:Lane_addon_sources.access -> keeper_caller:Keeper_access.caller ->
  scope:Keeper_access_scope.t -> visibility -> (unit, Lane_addon_operation.error) result
(** Whether the caller may do [scope] to such an installation now.
    [Policy_rejected] when they may not, and [Authorization_unread] when the
    authorization records cannot be read, so who may is not known. *)

(** Who reads a listing: the Lane authority the request came with, and who
    asks. *)
type reader = { access : Lane_addon_sources.access; keeper_caller : Keeper_access.caller }

val reader_of_request : Auth_gate.authenticated -> reader
(** The reader a request to the dashboard is, over HTTP or GraphQL: an Admin
    who signed in without a PAT and holds [CanAdmin] configures.
    A read-only Admin session, an Admin's PAT, a member and a
    service credential hold the Lane authority of their own name; a Player
    holds none. *)

val reads : reader -> visibility -> bool
(** Whether a listing shows [reader] an installation.
    - The operator's configuration: every one.
    - A person: what {!require_visibility_for_caller} lets them read by id,
      the installations of the Keepers they own among them.
    - A Keeper's turn, and a service credential that acts as the Keeper whose
      name it bears: what is shared and what is that Keeper's own
      ({!can_read}). *)

val visibility_covers : visibility -> visibility -> bool

val storage_input_allowed : shared_storage:bool -> visibility -> bool

val storage_input_error : string
