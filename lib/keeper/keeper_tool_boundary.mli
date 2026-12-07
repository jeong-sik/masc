(** Boundary for calling keeper tools from non-keeper entrypoints.

    This module owns conversion into {!Keeper_tool_surface.context} so server/tool
    dispatch code does not need to know keeper runtime context internals. *)

type 'a context = {
  config : Workspace.config;
  agent_name : string;
  sw : Eio.Switch.t;
  clock : 'a Eio.Time.clock;
  proc_mgr : Eio_unix.Process.mgr_ty Eio.Resource.t option;
  net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t option;
  invocation_ref : Tool_invocation_ref.t option;
  publication_recovery_provider :
    Keeper_publication_recovery_availability.provider;
}

val create :
  ?invocation_ref:Tool_invocation_ref.t ->
  config:Workspace.config ->
  agent_name:string ->
  sw:Eio.Switch.t ->
  clock:'a Eio.Time.clock ->
  proc_mgr:Eio_unix.Process.mgr_ty Eio.Resource.t option ->
  net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t option ->
  publication_recovery_provider:
    Keeper_publication_recovery_availability.provider ->
  unit ->
  'a context

val dispatch :
  ?judged_keeper:Keeper_id.Keeper_name.t ->
  ?keeper_caller:Keeper_access.caller ->
  _ context -> name:string -> args:Yojson.Safe.t -> Keeper_types_profile.tool_result option

val delegated_dispatch :
  ?invocation_ref:Tool_invocation_ref.t ->
  ?keeper_caller:Keeper_access.caller ->
  config:Workspace.config ->
  agent_name:string ->
  sw:Eio.Switch.t ->
  clock:'a Eio.Time.clock ->
  proc_mgr:Eio_unix.Process.mgr_ty Eio.Resource.t option ->
  net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t option ->
  publication_recovery_provider:
    Keeper_publication_recovery_availability.provider ->
  unit ->
  name:string ->
  args:Yojson.Safe.t ->
  Keeper_types_profile.tool_result option
