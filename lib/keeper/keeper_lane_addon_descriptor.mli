(** Serial external execution. Worker annotations do not grant authority.
    The exact frozen export shares one descriptor across observations/turns.
    The ephemeron cache lets the garbage collector clear the binding when
    the export becomes unreachable. *)
val create : Lane_addon_tool_export.t -> Keeper_tool_descriptor.t
