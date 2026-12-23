(** MASC Workspace - Core workspace hub.

    This module ties together all Workspace sub-modules (utils, state, lifecycle,
    init, status, task, query, agent, gc). *)

(** {1 Included sub-modules} *)

include module type of struct include Workspace_utils end
include module type of struct include Workspace_backlog end
include module type of struct include Workspace_bootstrap end
include module type of struct include Workspace_identity end
include module type of struct include Workspace_task_id end
include module type of struct include Workspace_state end
include module type of struct include Workspace_broadcast end
include module type of struct include Workspace_lifecycle end
include module type of struct include Workspace_init end
include module type of struct include Workspace_status end
include module type of struct include Workspace_task end
include module type of struct include Workspace_task_schedule end
include module type of struct include Workspace_query end
include module type of struct include Workspace_gc end
(** {1 Workspace lifecycle (overrides)} *)

(** Initialize MASC workspace with optional session binding.
    Wraps [Workspace_init.init] and calls [bind_session] when [agent_name] is provided. *)
val init : config -> agent_name:string option -> string
