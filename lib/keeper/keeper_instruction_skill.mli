(** Standalone instruction Skill tool ([keeper_skill]).

    Reads frozen instruction [SKILL.md] bodies and bundled resource files
    directly from {!Keeper_skill_catalog}. Emits lightweight non-blocking
    telemetry via {!Otel_metric_store}, {!Log.Keeper}, and
    {!Tool_dispatch.run_dispatch_observers} without any blocking causal
    activation ledger I/O. *)

val skill_tool_name : string
(** Canonical model-facing tool name (["keeper_skill"]). *)

type resource_location =
  { source_root : string
  ; ownership_root : string
        (** The no-follow boundary of the source, which for an imported
            plugin includes the path from the registered marketplace. *)
  ; directory : string
  ; resource_read_max_bytes : Skill_source_config.resource_read_max_bytes
  }

type instruction_skill =
  { reference : Skill_reference.t
  ; description : string
  ; body : string
  ; resource_location : resource_location option
  }

val instruction_skill
  :  ?resource_location:resource_location
  -> reference:Skill_reference.t
  -> description:string
  -> body:string
  -> unit
  -> instruction_skill

val instruction_skills_of_catalog : Keeper_skill_catalog.t -> instruction_skill list
(** Extract readable instruction entries with their frozen exact references and
    resource roots from [skill_catalog]. *)

val instruction_skill_description
  :  available_list:Skill_source_config.available_list
  -> instruction_skill list
  -> string
(** Render the progressive-disclosure [keeper_skill] tool description: one row
    per carried Skill. A row is the Skill's name, followed by its one-line
    description when [available_list] is [Names_and_descriptions]. *)

val available_list_missing : Tool_bridge.schema_error
(** Skills are listed but the turn's Skill snapshot has no accepted [[skills]]
    table to say how to list them. *)

val listing
  :  available_list:Skill_source_config.available_list option
  -> instruction_skill list
  -> ( (Skill_source_config.available_list * instruction_skill list) option
     , Tool_bridge.schema_error )
     result
(** The Available list a turn shows: [None] when it carries no Skill. Skills
    without a list setting are [available_list_missing], never a default. *)

val instruction_skill_schema_tool
  :  available_list:Skill_source_config.available_list
  -> instruction_skills:instruction_skill list
  -> (Agent_core.Tool.t, Tool_bridge.schema_error) result
(** Handler-free [keeper_skill] schema tool with the exact same description and
    input schema as {!make_instruction_skill_tool}. *)

val make_instruction_skill_tool
  :  config:Workspace.config
  -> ?keeper_name:string
  -> ?assess_applicability:
       (reference:Skill_reference.t -> body:string -> System_one_skill_applicability.t)
  -> ?on_result:(input:Yojson.Safe.t -> Tool_result.result -> unit)
  -> ?skill_row_for_name:
       (string -> Keeper_capability_surface.skill_capability option)
  -> ?outside_selection_skills:instruction_skill list
  -> available_list:Skill_source_config.available_list
  -> instruction_skills:instruction_skill list
  -> unit
  -> (Agent_core.Tool.t, Tool_bridge.schema_error) result
(** Executable [keeper_skill] tool. Concurrent, read-only, lightweight
    telemetry only.

    A call names a Skill by [identity.name]. [identity.source_id],
    [identity.package_id] and [content_revision] are optional, and each one the
    call writes must equal the carried Skill's own. The call reads the one
    carried Skill it admits. When it admits none or several it is refused, and
    the refusal prints the references carried under that name, or the carried
    names when no Skill has that name. Given [skill_row_for_name] (the frozen
    surface's {!Keeper_capability_surface.skill_row_for_name}), the last
    refusal also says why: no Skill of that name is in the catalog, or the
    Skill is outside the keeper's [[skills] names] selection, or this turn
    cannot execute it. [skill_row_for_name] defaults to [fun _name -> None],
    which makes every absent name read as [no Skill of the catalog is named
    …]: it is only for a caller with no catalog to ask. A caller that holds a
    frozen capability surface must pass
    {!Keeper_capability_surface.skill_row_for_name} of that surface, or a
    Skill the catalog holds outside this keeper's selection is reported as a
    name no source holds.

    [assess_applicability] is asked once about each Skill body a call reads,
    never about a resource file. Its advice goes before the body, and neither
    an answer nor a failure withholds the body.

    A body, or a resource up to its location's
    [resource_read_max_bytes] ({!Skill_source_config.skill_file_max_bytes}),
    is returned inline up to the provider wire boundary and projected to a
    structured blob handle with a preview above it. A resource over the read
    bound is refused with its observed size and the bound. *)
