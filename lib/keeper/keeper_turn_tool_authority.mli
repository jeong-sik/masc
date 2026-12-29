(** The Tool descriptors a Keeper turn runs with. A turn captures them once and
    hands the same list to its prompt, its executable bundle and the dashboard
    preview. *)

type t = private { descriptors : Keeper_tool_descriptor.t list }

val capture : config:Workspace.config -> keeper_name:string -> t
(** Built-ins available to this Keeper, then its Lane Add-on exports.
    A memory selector without an admitted destination is absent from both
    direct tools and discovery. Its handler still checks at invocation. *)

val capture_with_exports :
  config:Workspace.config -> keeper_name:string -> exports:Lane_addon_tool_export.t list -> t
(** Reuse the exact export snapshot used for a preview's diagnostics. *)
