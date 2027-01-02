(** Serial external execution. Worker annotations do not grant authority.
    The exact frozen export shares one descriptor across observations/turns.
    The ephemeron cache lets the garbage collector clear the binding when
    the export becomes unreachable. *)
val create : Lane_addon_tool_export.t -> Keeper_tool_descriptor.t

(** The descriptors with the shared machines' worker tools replaced by the one
    set that calls them ({!Machine_tools}). It is given what is left after a
    Keeper's allow and deny lists, which name the worker tools, so a machine
    the lists leave out is not among the ones the tool offers. The same
    exports make the same descriptors. *)
val with_machine_tools : Keeper_tool_descriptor.t list -> Keeper_tool_descriptor.t list
