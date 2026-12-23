open Masc_tui_core
open Masc_tui_net
open Masc_tui_protocol

type planning = Wire_planning.planning_snapshot * Wire_planning.task_backlog_counts

type t = {
  mu : Stdlib.Mutex.t;
  endpoint : Http_client.endpoint Atomic.t;
  publish : Http_client.endpoint -> unit;
  mutable credential : Local_operator_login.credential_source;
  mutable auth_methods : Rbac.auth_methods option;
  mutable health_epoch : Epoch.t;
  mutable task_slot : (Epoch.t * Wire_tasks.task list Http_client.revalidation_slot) option;
  mutable planning_slot : (Epoch.t * planning Http_client.revalidation_slot) option;
}

let create ~endpoint ~credential ~publish =
  let endpoint =
    Http_client.with_credential endpoint (Local_operator_login.credential_value credential)
  in
  {
    mu = Stdlib.Mutex.create ();
    endpoint = Atomic.make endpoint;
    publish;
    credential;
    auth_methods = None;
    health_epoch = Epoch.initial;
    task_slot = None;
    planning_slot = None;
  }

let endpoint t = Atomic.get t.endpoint

let forget_planning_locked t =
  t.task_slot <- None;
  t.planning_slot <- None

let forget_planning t = Stdlib.Mutex.protect t.mu (fun () -> forget_planning_locked t)

let publish_locked t endpoint =
  let endpoint =
    Http_client.with_credential endpoint (Local_operator_login.credential_value t.credential)
  in
  if endpoint <> Atomic.get t.endpoint then forget_planning_locked t;
  Atomic.set t.endpoint endpoint;
  t.publish endpoint

let set_credential_locked t credential =
  t.credential <- credential;
  publish_locked t (Atomic.get t.endpoint)

let set_credential t credential =
  Stdlib.Mutex.protect t.mu (fun () -> set_credential_locked t credential)

let set_workspace_guard t guard =
  Stdlib.Mutex.protect t.mu (fun () ->
      publish_locked t (Http_client.with_guard (Atomic.get t.endpoint) guard))

let note_auth_methods t ~epoch ~stream_epoch auth_methods =
  Stdlib.Mutex.protect t.mu (fun () ->
      if Epoch.compare epoch t.health_epoch < 0 || Epoch.compare epoch stream_epoch < 0 then false
      else begin
        t.health_epoch <- epoch;
        t.auth_methods <- Some auth_methods;
        publish_locked t (Atomic.get t.endpoint);
        true
      end)

let uses_discovered_credential t =
  Stdlib.Mutex.protect t.mu (fun () ->
      match t.credential with
      | Local_operator_login.Credential_explicit _ -> false
      | Local_operator_login.Credential_discovered_local _ -> true)

let replace_discovered_credential t credential =
  Stdlib.Mutex.protect t.mu (fun () ->
      match t.credential with
      | Local_operator_login.Credential_explicit _ -> ()
      | Local_operator_login.Credential_discovered_local _ -> set_credential_locked t credential)

let check_local_login_locked t =
  match t.credential, t.auth_methods with
  | Local_operator_login.Credential_explicit _, (Some _ | None) ->
      Error "explicit credential override active"
  | Local_operator_login.Credential_discovered_local _, Some { Rbac.local_operator = true; _ } -> Ok ()
  | Local_operator_login.Credential_discovered_local _, (Some { Rbac.local_operator = false; _ } | None) ->
      Error "local-login is unavailable on this server"

let local_login_endpoint t =
  Stdlib.Mutex.protect t.mu (fun () ->
      Result.map (fun () -> Atomic.get t.endpoint) (check_local_login_locked t))

let accept_local_login t credential =
  Stdlib.Mutex.protect t.mu (fun () ->
      Result.map
        (fun () ->
          set_credential_locked t (Local_operator_login.Credential_discovered_local credential))
        (check_local_login_locked t))

(* A read from an epoch the screens have already left gets a slot of its own. *)
let slot ~epoch ~stream_epoch ~held ~hold =
  match held with
  | Some (owner, slot) when Epoch.equal epoch owner -> slot
  | Some _ | None ->
      let slot = Http_client.revalidation_slot () in
      if Epoch.compare epoch stream_epoch >= 0 then hold (epoch, slot);
      slot

let task_slot t ~epoch ~stream_epoch =
  Stdlib.Mutex.protect t.mu (fun () ->
      let slot =
        slot ~epoch ~stream_epoch ~held:t.task_slot ~hold:(fun held -> t.task_slot <- Some held)
      in
      (Atomic.get t.endpoint, slot))

let planning_slot t ~epoch ~stream_epoch =
  Stdlib.Mutex.protect t.mu (fun () ->
      let slot =
        slot ~epoch ~stream_epoch ~held:t.planning_slot ~hold:(fun held ->
            t.planning_slot <- Some held)
      in
      (Atomic.get t.endpoint, slot))
