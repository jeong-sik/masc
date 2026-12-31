(** Declares the mac-apps Add-on in a workspace on a Mac, so that an install is all it takes. A Keeper gets its
    tools when its settings turn them on ([\[keeper.tools\] mac_apps]), and no other Keeper does. *)

type outcome =
  | Not_on_a_mac  (** The host is no Mac that masc runs on. Nothing is written. *)
  | No_config_root
      (** The workspace has no config folder yet. Nothing is written: a server
          that finds one takes it for the operator's and does not fill it. *)
  | Declared of { path : string }
  | There_already
      (** A declaration names the package, or has the file's name. It is left
          as it is, also when it says [enabled = false]. *)
  | Unread of Lane_addon_config.issue list
      (** These declarations cannot be read, and one of them can name the
          package. Nothing is written until they can. *)

val declare : host:Sandbox_readiness.host -> base_path:string -> (outcome, string) result
(** Once the package is in the workspace ({!Carried_addon_setup.run}). The error says why nothing was declared, for one
    because the package is not there. *)

type note =
  | Routine of string
  | Trouble of string  (** The package is not declared, and the operator has to do something first. *)

val note : (outcome, string) result -> note option
(** What to tell about {!declare}, if anything. *)
