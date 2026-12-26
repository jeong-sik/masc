(** What a reader sees of the declarations and instances: the whole listing, the live listing, and a slice of the observed rows. *)

type retained_image_error =
  | Image_instance_unavailable
      (** No instance of that id, one whose record cannot be read, or one this
          caller may not read. They are not told apart. *)
  | Image_observation_uncommitted of { committed : int }
      (** [seq] is outside 1 through [committed]. *)
  | Image_not_in_observation
      (** No row of that observation names the picture as evidence. *)
  | Image_missing  (** The row names it; the store holds no file for it. *)
  | Image_too_large
  | Image_unreadable of string

val read_retained_image
  :  keeper_caller:Keeper_access.caller
  -> config:Workspace.config
  -> access:Lane_addon_sources.access
  -> instance_id:string
  -> seq:int
  -> max_bytes:int
  -> Lane_addon_types.evidence
  -> (string, retained_image_error) result
(** The bytes of one picture ({!Lane_addon_store.png_blob_reference_of_uri})
    that a row of observation [seq], past ones included, names as evidence.
    [access] must read the instance as it does for [Slice], and
    {!Lane_addon_retained_binding.authorize_retained_read} must admit
    [keeper_caller]. [max_bytes] bounds the picture. *)

type configuration_detail = Whole | Brief

val configuration_json :
  ?detail:configuration_detail -> Lane_addon_instance.manager ->
  reader:Lane_addon_visibility.reader -> Yojson.Safe.t

val current_output :
  config:Workspace.config -> reader:Lane_addon_visibility.reader ->
  Lane_addon_config.declaration -> (string * Lane_addon_types.output) option
(** The instance and its output when this declaration has one ready worker
    the reader can see. Never starts or reconciles a worker. *)

type shown =
  | Every_instance  (** What runs and every saved record. *)
  | Live_only
  | One_instance of string
      (** Running or saved. [Error] when this caller can read neither. *)

val snapshot :
  Lane_addon_instance.manager -> reader:Lane_addon_visibility.reader -> shown ->
  (Yojson.Safe.t * string list, string) result
(** The instances and the configuration, and the installations it shows. A
    store of records that cannot be listed is an [Error] for every reader. *)

val live_listing :
  Lane_addon_instance.manager -> reader:Lane_addon_visibility.reader ->
  Yojson.Safe.t * string list

val slice :
  Lane_addon_instance.manager -> reader:Lane_addon_visibility.reader ->
  (string * Yojson.Safe.t) list ->
  (Yojson.Safe.t * string list, Lane_addon_operation.error) result
