(** Boundary for calling keeper tools from non-keeper entrypoints. *)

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

let create
      ?invocation_ref
      ~config
      ~agent_name
      ~sw
      ~clock
      ~proc_mgr
      ~net
      ~publication_recovery_provider
      ()
  =
  { config
  ; agent_name
  ; sw
  ; clock
  ; proc_mgr
  ; net
  ; invocation_ref
  ; publication_recovery_provider
  }

let to_tool_keeper_context (ctx : _ context) : _ Keeper_tool_surface.context =
  {
    Keeper_tool_surface.config = ctx.config;
    agent_name = ctx.agent_name;
    sw = ctx.sw;
    clock = ctx.clock;
    proc_mgr = ctx.proc_mgr;
    net = ctx.net;
    publication_recovery_provider = ctx.publication_recovery_provider;
  }

let dispatch ?judged_keeper ?keeper_caller ctx ~name ~args =
  Keeper_tool_surface.dispatch
    ?invocation_ref:ctx.invocation_ref
    ?judged_keeper
    ?keeper_caller
    (to_tool_keeper_context ctx)
    ~name
    ~args

(* TEL-OK: this only closes over Keeper-owned context; dispatch remains observed downstream. *)
let delegated_dispatch
      ?invocation_ref
      ?keeper_caller
      ~config
      ~agent_name
      ~sw
      ~clock
      ~proc_mgr
      ~net
      ~publication_recovery_provider
      ()
  =
  let ctx =
    create
      ?invocation_ref
      ~config
      ~agent_name
      ~sw
      ~clock
      ~proc_mgr
      ~net
      ~publication_recovery_provider
      ()
  in
  fun ~name ~args -> dispatch ?keeper_caller ctx ~name ~args
;;
