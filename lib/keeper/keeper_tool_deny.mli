(** Explicit selectors allow denying a dynamic export before it is attached.
    [addon:NAME] selects exactly NAME from Lane Add-ons, never a host tool.
    The caller says which names an export goes by: a shared machine's has the
    name of its worker's tool and those of the tools in {!Machine_tools} that
    reach it. *)
type selector = Builtin of string | Lane_addon of string
val parse : string -> selector
val matches : lane_addon:bool -> name:string -> string -> bool
