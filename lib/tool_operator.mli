type 'a context = {
  config : Workspace.config;
  agent_name : string;
  sw : Eio.Switch.t;
  clock : 'a Eio.Time.clock;
  proc_mgr : Eio_unix.Process.mgr_ty Eio.Resource.t option;
  net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t option;
  delegated_dispatch :
    (name:string -> args:Yojson.Safe.t -> Tool_result.result option) option;
  mcp_session_id : string option;
}

type tool_result = Tool_result.result

val dispatch :
  ?judged_keeper:Keeper_id.Keeper_name.t ->
  ?keeper_caller:Keeper_access.caller ->
  float Eio.Time.clock_ty context ->
  name:string ->
  args:Yojson.Safe.t ->
  Tool_result.result option

val remote_schemas : unit -> Masc_domain.tool_schema list
val remote_tool_names : unit -> string list

val register_operator_tools :
  dispatch:(?judged_keeper:Keeper_id.Keeper_name.t -> ?keeper_caller:Keeper_access.caller -> float Eio.Time.clock_ty context -> name:string -> args:Yojson.Safe.t -> Tool_result.result option) ->
  remote_schemas:Masc_domain.tool_schema list ->
  unit
