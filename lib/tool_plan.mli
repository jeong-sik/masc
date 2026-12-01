
(** Plan Tool Handlers

    Extracted from mcp_server_eio.ml. Callers reach all three tools through
    [dispatch] by name; no handler is exported.

    3 tools: plan_set_task, plan_get_task, plan_clear_task
*)

(** Tool handler context *)
type context = {
  config: Workspace.config;
  agent_name: string;
}

(** {1 Dispatcher} *)

(** Dispatch plan tool by name. Returns None if not a plan tool. *)
val dispatch : context -> name:string -> args:Yojson.Safe.t -> Tool_result.result option

(* Plan tool schemas are declared in config/tools/masc_plan_*.toml and
   surfaced through Tool_schemas_misc.schemas in the Config chain. *)
