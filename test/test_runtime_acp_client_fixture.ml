open Alcotest
open Masc

let parse_prompt_usage =
  Runtime_acp_session_update.parse_prompt_usage_for
    ~channel:Runtime_acp_driver.Usage_over_acp
    ~span:Runtime_acp_driver.Counts_per_prompt

let session_failure_name : Keeper_official_client_session_store.failure -> string = function
  | Transient failure -> Keeper_official_client_session_store.transient_failure_to_string failure
  | Recovery failure -> Keeper_official_client_session_store.recovery_failure_to_string failure
;;

(* [start] lists the installed Muse plugins with [<cli> plugins list --json]
   and the personal skills with [<cli> skills list --source user --json]
   before it spawns the host. A stand-in host written in Python runs behind
   this shim, which answers both listings with nothing. *)
let muse_python_shim ~dir =
  let shim = Filename.concat dir "muse-shim" in
  Out_channel.with_open_text shim (fun oc -> output_string oc
    {|#!/bin/sh
if [ "$1" = plugins ]; then
  printf '{"plugins":[]}\n'
  exit 0
fi
if [ "$1" = skills ]; then
  printf '{"skills":[],"diagnostics":[]}\n'
  exit 0
fi
exec python3 "$@"
|});
  Unix.chmod shim 0o755;
  shim
;;

(* A stand-in [muse] reads a fixture inventory and reports one hook per
   plugin. As an ACP host it records the arguments it starts with. *)
let with_variable name value f =
  let previous = Sys.getenv_opt name in
  Unix.putenv name value;
  Fun.protect
    ~finally:(fun () ->
      match previous with
      | Some value -> Unix.putenv name value
      | None -> Unix.unsetenv name)
    f
;;

(* The name the bridge of the Keeper [keeper-a] has under [driver]. *)
let bridge_name_of driver = Runtime_acp_profile.bridge_server_name driver ~owner:"keeper-a"

let prepare_tool_choice ~tools ~turn_count choice =
  let hooks = {Agent_core.Hooks.empty with before_turn_params = Some (function
      | Agent_core.Hooks.BeforeTurnParams {current_params; _} ->
          Agent_core.Hooks.AdjustParams {current_params with tool_choice = choice}
      | _ -> Agent_core.Hooks.Continue)} in
  match Keeper_official_client_host.prepare_turn
        ~runtime_label:"Muse" ~keeper_name:"surface" ~turn_count ~system_prompt:"Test Keeper"
        ~tools ~initial_messages:[] ~model_input_projection:None
        ~hooks:(Some hooks) ~composed_context:None ~configured_reasoning_effort:None with
  | Ok prepared -> prepared
  | Error error -> fail (Agent_core.Error.to_string error)
;;

type fake_pool_entry =
  { id : int
  ; turn_mutex : Eio.Mutex.t
  ; mutable alive : bool
  ; mutable closed : bool
  }

let rec rm_rf path =
  match Unix.lstat path with
  | stat ->
    if stat.Unix.st_kind = Unix.S_DIR
    then (
      Array.iter (fun name -> rm_rf (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path)
    else Unix.unlink path
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
;;

let with_xdg_data_home dir f = with_variable "XDG_DATA_HOME" dir f
