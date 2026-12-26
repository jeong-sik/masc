(** Standalone read-only GraphQL projection for Lane Add-on endpoints
    ([/api/v1/lane-addons], [/api/v1/lane-addons/asks],
    [/api/v1/lane-addons/package-catalog], [/api/v1/lane-addons/package-preview],
    [/api/v1/lane-addons/declaration], [/api/v1/lane-addons/slice],
    [/api/v1/lane-addons/actions]).

    Binary machine streams ([/api/v1/lane-addons/live/screen.png],
    [/api/v1/lane-addons/live/sound.wav]) and pre-compressed machine spectator
    frames ([/api/v1/lane-addons/live]) remain on REST.

    Polymorphic in ['ctx] so this module never depends on {!Graphql_api} or
    [masc.server]. Blocking filesystem and runtime reads offload via
    {!Domain_pool_ref.submit_io_or_inline}. Every non-[Node] object avoids bare
    [id] fields so Relay store normalization never collides. *)

type image_inspection =
  | Image_available of { digest : string }
  | Image_unverified of { detail : string; timed_out : bool }

val install_image_inspector :
  (Lane_addon_types.package -> image_inspection) -> unit
(** Register the live server's container image inspector from [masc.server]
    without introducing a library dependency cycle. When absent (offline tests
    or pre-boot), container image checks report [Image_unverified] honestly. *)

val install_confidential_component : (string -> bool) -> unit
(** Register the list of [masc.server] with the path components that its
    workspace file route never serves. A caller that is not the operator
    previews a manifest of the workspace only when no component of its path is
    on that list ({!Lane_addon_manifest.resolve_for_preview}). When absent,
    such a caller previews installed packages alone. *)

type request
val create_request : Workspace.config -> request
(** Create once per GraphQL request. Memoizes the last [Query.laneAddons]
    snapshot that names no instance, whole or live only, within the request and
    performs no I/O until a field executes. *)

type authorized =
  { request : request
  ; caller : Auth_gate.authenticated
  ; access : Lane_addon_sources.access
  }

type ask_row_view
(** One question an installation asked, with how it was settled. *)

type 'ctx bundle =
  { query_fields : ('ctx, unit) Gql_field_error.Schema.field list
  ; pool_fields : ('ctx, unit) Gql_field_error.Schema.field list
        (** [[laneAddons]], for {!Graphql_execution.create}: its root reads the
            instances as a pool job already, and every field below takes its
            value from that reading. *)
  ; ask_typ : ('ctx, ask_row_view option) Gql_field_error.Schema.typ
  }

val load_ask :
  authorized -> Graphql_node_ref.lane_addon_ask -> ask_row_view Graphql_node_ref.loaded
(** The question [laneAddonAsks(includeResolved: true)] lists under this
    declaration and id. [Hidden] when the list has none, [Failed] with the
    root's detail when the questions cannot be read. *)

val make_bundle :
  receipt_readers:('ctx -> (External_activity.owner list, Gql_field_error.t) result) ->
  authorize:('ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) ->
  unit -> 'ctx bundle
(** [make_bundle ~receipt_readers ~authorize ()] builds the [LaneAddonAsk] type and these root
    fields once, when constructing the schema:
    - [Query.laneAddons(instanceId: String, includeRetained: Boolean)] ([CanReadState])
    - [Query.laneAddonAsks(expectedBasePath: String, expectedMascRoot: String, includeResolved: Boolean)] ([CanReadState])
    - [Query.laneAddonPackageCatalog(checkImages: Boolean)] ([CanReadState])
    - [Query.laneAddonPackagePreview(manifestPath: String!)] ([CanReadState])
    - [Query.laneAddonDeclaration(sourcePath: String!)] ([CanAdmin])
    - [Query.laneAddonSlice(laneId: String, runId: String, since: Float, until: Float)] ([CanReadState])
    - [Query.laneAddonActionStatus(instanceId: String!, requestId: String!)] ([CanReadState]) *)

module For_testing : sig
  val with_image_inspector :
    (Lane_addon_types.package -> image_inspection) option -> (unit -> 'a) -> 'a
end
