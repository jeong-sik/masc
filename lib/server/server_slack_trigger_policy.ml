module Gw = Slack_gateway_state

(* ---------------------------------------------------------------- *)
(* Config                                                           *)
(* ---------------------------------------------------------------- *)

(* Each Keeper's own app takes its tokens from its app file once, at start
   ({!Server_slack_keeper_apps}), so this gateway reads no process
   environment. *)

(* Trigger policy when none is configured (empty/unset): the value this
   build's config/runtime.toml holds, the same value the settings screen shows
   as the default. A shipped value the grammar rejects is a broken build. *)
let default_trigger_policy () : Gw.trigger_policy =
  let key = String.concat "." [ Runtime_toml_namespace.(key Slack); "trigger_policy" ] in
  match Gw.parse_trigger_policy (Shipped_runtime_toml.string key) with
  | Ok policy -> policy
  | Error detail ->
    raise (Env_config_core.Config_error (Printf.sprintf "this build's %s: %s" key detail))
;;

(* The TOML walk lives in [Connector_trigger_policy]: this module and the
   Discord sibling each carried a byte-for-byte copy of it. A missing file or
   missing key is "unset" (default applies); an unreadable file, malformed
   TOML, wrong field type, or a value the strict grammar rejects is an explicit
   load error and the gateway does not start — never a silent fallback onto a
   policy the operator did not write (masc#25123 / PR #25126 recut).

   Both types are re-exported by type equation rather than aliased, so this
   module still publishes the constructor names its suite reads. *)

module Policy_load = Connector_trigger_policy.Make (struct
  type policy = Gw.trigger_policy

  let table = Runtime_toml_namespace.(key Slack)
  let parse = Gw.parse_trigger_policy
  let default = default_trigger_policy
end)

type trigger_policy_toml_load = Policy_load.load =
  | Runtime_toml_missing
  | Trigger_policy_missing
  | Trigger_policy_loaded of Gw.trigger_policy

type trigger_policy_load_error = Connector_trigger_policy.load_error =
  | Runtime_toml_unreadable of { path : string; detail : string }
  | Runtime_toml_invalid of { path : string; detail : string }
  | Trigger_policy_invalid of { path : string; detail : string }

let trigger_policy_load_error_to_string = function
  | Runtime_toml_unreadable { path; detail } ->
    Printf.sprintf "cannot read %s: %s" path detail
  | Runtime_toml_invalid { path; detail } ->
    Printf.sprintf "invalid TOML in %s: %s" path detail
  | Trigger_policy_invalid { path; detail } ->
    Printf.sprintf "invalid slack.trigger_policy in %s: %s" path detail
;;

let load_trigger_policy_from_toml ~path = Policy_load.load_from_toml ~path

(* runtime.toml > default — the precedence config/runtime.toml documents for
   this key. A missing file, a missing key and a blank value all mean unset. *)
let resolved_trigger_policy () = Policy_load.resolve ()

let resolved_trigger_policy_for_base_path ~base_path =
  let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  match load_trigger_policy_from_toml ~path with
  | Error _ as error -> error
  | Ok (Trigger_policy_loaded policy) -> Ok policy
  | Ok (Runtime_toml_missing | Trigger_policy_missing) -> Ok (default_trigger_policy ())
;;

let trigger_policy_sync_mu = Cross_context_mutex.create ()
let last_slack_policy_commit_order : Runtime.config_commit_order option ref = ref None
let last_slack_override_clear_order : Runtime.config_commit_order option ref = ref None

let apply_trigger_policy ?commit_order ?clear_override_for_base_path ?actor policy =
  Cross_context_mutex.with_lock trigger_policy_sync_mu (fun () ->
    let apply_in_order latest apply =
      match commit_order, !latest with
      | Some order, Some prev when Runtime.compare_config_commit_order order prev < 0 -> ()
      | _ ->
        Option.iter (fun order -> latest := Some order) commit_order;
        apply ()
    in
    apply_in_order last_slack_policy_commit_order (fun () ->
      Connector_trigger_params.set_slack_configured policy);
    (* A later enable reads the committed default but never clears an
       override. A pending explicit policy edit must still do that once. *)
    Option.iter
      (fun base_path ->
         apply_in_order last_slack_override_clear_order (fun () ->
           Runtime_params.clear ~base_path ?actor Connector_trigger_params.slack))
      clear_override_for_base_path)
;;

(* What the gateway judges by right now: the operator's override when the
   params surface holds one, otherwise what runtime.toml said at boot. Read
   per step by the client, so a change lands on the next message. *)
let current_trigger_policy () =
  Runtime_params.get Connector_trigger_params.slack
;;
