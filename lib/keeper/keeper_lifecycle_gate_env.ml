open Keeper_meta_contract

(* Global kill-switches from their owning env readers. *)
let global () : Keeper_lifecycle_gate.flags =
  let autonomous = Env_config_keeper.KeeperBootstrap.enabled () in
  { reactive = Env_config_keeper.KeeperReactive.enabled ()
  ; proactive = autonomous
  ; autonomous
  }

(* One declarative mode owns both spontaneous initiative and automatic owner
   restoration. Requested work is admitted separately from this projection. *)
let meta_flags (m : keeper_meta) : Keeper_lifecycle_gate.flags =
  { reactive = true
  ; proactive = Keeper_activation_mode.spontaneous m.activation_mode
  ; autonomous = Keeper_activation_mode.restore_owner m.activation_mode
  }

let enabled (gate : Keeper_lifecycle_gate.gate) (m : keeper_meta) : bool =
  Keeper_lifecycle_gate.gate_enabled gate ~global:(global ()) ~meta:(meta_flags m)
