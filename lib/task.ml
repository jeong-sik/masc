(** Exposes [Masc_task_handlers] sub-modules as the bare
    [Task] namespace in the main [masc] library.

    Kept at the [lib/] root so that [include_subdirs unqualified] callers
    can refer to [Task.Tool.dispatch], [Task.Schemas], etc. without
    qualifying through [Masc_task_handlers]. This is the single namespace
    boundary and also owns tool registration side effects in the main library
    linkage unit. *)

module Tool = Masc_task_handlers.Tool_task
module History_page = Masc_task_handlers.Task_history_page
module Goal_assignment = Masc_task_handlers.Task_goal_assignment
module Schemas = Masc_task_handlers.Tool_task_schemas
module Handlers = Masc_task_handlers.Tool_task_handlers
module Completion_review = Masc_task_handlers.Tool_task_completion_review
module Args = Masc_task_handlers.Tool_task_args
module Anti_rationalization = Masc_task_handlers.Anti_rationalization
module Planning_eio = Masc_task_handlers.Planning_eio

(* Registration walks Tool_name.Task_name, the same vocabulary
   [Schemas.schemas] is derived from.

   The registered name still comes from the declaration, not from
   [to_string]: [schema_for] maps a constructor to a pre-loaded value rather
   than looking one up by name, so the two agree today but not by
   construction, and the declaration is what clients are served. *)
let () =
  List.iter
    (fun name ->
       let schema = Schemas.schema_for name in
       Tool_spec.register
         (Tool_spec.of_catalog
            ~name:schema.name
            ~description:schema.description
            ~module_tag:Tool_dispatch.Mod_task
            ~input_schema:schema.input_schema
            ~handler_binding:Tag_dispatch))
    Tool_name.Task_name.all
