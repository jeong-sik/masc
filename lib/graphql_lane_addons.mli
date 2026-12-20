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

type request
val create_request : Workspace.config -> request
(** Create once per GraphQL request. Memoizes an unfiltered
    [Query.laneAddons] snapshot within the request and performs no I/O until a
    field executes. *)

type authorized =
  { request : request
  ; caller : Auth_gate.authenticated
  ; access : Lane_addon_sources.access
  }

val make_fields :
  ?receipt_readers:('ctx -> (External_activity.owner list, Gql_field_error.t) result) ->
  authorize:('ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) ->
  unit -> ('ctx, unit) Gql_field_error.Schema.field list
(** [make_fields ~authorize] returns:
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
