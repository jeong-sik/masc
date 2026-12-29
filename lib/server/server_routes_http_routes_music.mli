(** Operator access to the workspace's running Music Studio installation. *)
val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t

val declaration_arguments : Workspace.config -> string list
(** The project folder the running Studio accepts for this workspace. *)

module For_testing : sig
  val holds_these_songs : masc_root:string -> package_source:Lane_addon_config.package_source ->
    command:string list -> bool
  val active_lane :
    ready:(Lane_addon_inventory.inventory_instance -> bool) ->
    Lane_addon_inventory.inventory_instance list -> Lane_addon_inventory.inventory_instance option

  val read_instrument :
    executable:string option -> holds_tag:(string -> bool) -> path:string ->
    bank:int -> program:int ->
    (string * string option, Soundfont_reading_laws.refusal) result
  (** An instrument's tag, and its bytes unless the request holds that tag.
      [executable] is the digest of the program that cuts it out. Raises where
      the file cannot be read. *)

  (** What keeps this masc from opening Studio: the build carries none, or
      there is no Node program on [PATH]. *)
  type missing = Studio | Node

  val studio : files:Lane_addon_carried.file list -> node:string option -> (string, missing) result
  (** The Node program for the commands, when the package has the page and the
      program. *)

  val asked_page_file : files:Lane_addon_carried.file list -> string -> (string * string) option
  (** The content type and bytes for ["<revision>/<name>"] on the page's
      allowlist, including the optional MIDI preparation worker. None for
      other builds, missing assets and the package's Node programs. *)

  val revision : string
  (** The revision that the page is asked for by, and that the terminal expects
      of its music programs: [scripts/install-alphatex.sh --revision] at build
      time. *)
end
