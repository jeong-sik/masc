(** The Tool descriptors a Keeper turn runs with. A turn captures them once and
    hands the same list to its prompt, its executable bundle and the dashboard
    preview. *)

type t = private { descriptors : Keeper_tool_descriptor.t list }

val capture : config:Workspace.config -> keeper_name:string -> t
(** Every built-in Tool descriptor followed by the descriptors of the Lane
    Add-on exports attached to [keeper_name] now. What woke the turn is not
    asked. *)

val capture_with_exports :
  config:Workspace.config -> keeper_name:string -> exports:Lane_addon_tool_export.t list -> t
(** Reuse the exact export snapshot used for a preview's diagnostics. *)
