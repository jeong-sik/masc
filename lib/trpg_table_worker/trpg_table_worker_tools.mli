(** The tools that the worker advertises, and what each takes.

    Every object of an action's schema is closed: the host refuses a member
    that another kind uses before the worker sees it. *)

val observe : string
val act : string
val host_requests : string
val host_result : string

(** {1 What Keepers call} *)

val table : string
val turn : string
val resolve : string
val open_campaign : string
val design : string
val design_note : string

val effects : Yojson.Safe.t
(** What each of them leaves in the worker's last observation. *)

val all : Trpg_table.Package.t -> (Mcp_protocol.Mcp_types.tool list, string) result
(** The host's ports and then the Keepers' tools. A campaign keeps the ruleset
    that it opened with, so naming the package's rulesets here says only which
    a new campaign may open with. Refused if the package holds a theme or a
    ruleset that the action form has no name for. *)
