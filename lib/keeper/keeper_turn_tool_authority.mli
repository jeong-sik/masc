(** The Tool descriptors a Keeper turn runs with. A turn captures them once and
    hands the same list to its prompt, its executable bundle and the dashboard
    preview. *)

type t = private
  { descriptors : Keeper_tool_descriptor.t list
  ; withheld_skill_sources : string list
      (** Where the Skills of Add-ons come from whose tools this Keeper does not
          get. The surface built from this leaves those Skills out. *)
  }

val capture : config:Workspace.config -> keeper_name:string -> t
(** Built-ins available to this Keeper, followed by its Lane Add-on exports.
    The request narrows this list to its offered and discoverable tools. *)

val capture_with_exports :
  config:Workspace.config -> keeper_name:string -> exports:Lane_addon_tool_export.t list -> t
(** Reuse the exact export snapshot used for a preview's diagnostics. *)
