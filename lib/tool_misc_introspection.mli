(** The built-in tool inventory and operator configuration reader. *)

type tool_result = Tool_result.result

type entry =
  { name : string
  ; backend : string  (** The tool that runs a call to [name]. *)
  ; description : string
  ; domain : Tool_domain.t
  ; family : string option
  ; surfaces : Capability_registry.surface list
  ; dispatch_registered : bool
  ; metadata : Tool_catalog.metadata option
    (** [None] for a name the catalog does not register. The catalog's
        fallback for such a name is a policy, not a fact about the tool. *)
  ; doc_refs : string list
  ; prompt_hints : string list
  }

val inventory : Tool_dispatch.Snapshot.t -> entry list
(** Every built-in tool, including those no public surface lists, sorted by
    name. Metadata and dispatch come from this one registry publication. *)

val handle_config : tool_name:string -> start_time:Tool_timing.started -> Yojson.Safe.t -> tool_result
(** [handle_config ~tool_name ~start_time args] returns the auth-config
    snapshot filtered by [args.category] (optional string).  Read-only. *)
