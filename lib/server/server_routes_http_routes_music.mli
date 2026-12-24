(** Operator access to the workspace's running Music Studio installation. *)
val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t

module For_testing : sig
  val matches_workspace_manifest : masc_root:string -> companion:string ->
    manifest_path:string -> command:string list -> bool
  val active_lane :
    revision:string -> ready:(Lane_addon_runtime.inventory_instance -> bool) ->
    Lane_addon_runtime.inventory_instance list -> Lane_addon_runtime.inventory_instance option

  val read_instrument :
    executable:string option -> holds_tag:(string -> bool) -> path:string ->
    bank:int -> program:int ->
    (string * string option, Soundfont_reading_laws.refusal) result
  (** An instrument's tag, and its bytes unless the request holds that tag.
      [executable] is the digest of the program that cuts it out. Raises where
      the file cannot be read. *)

  val expected_companion_revision : string
  (** The Music companion revision this build was made from:
      [scripts/install-alphatex.sh --revision] at build time. *)
end
