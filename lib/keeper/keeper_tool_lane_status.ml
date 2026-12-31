(* keeper_lane_status: the execution lane's own account of
   itself, read from what this process already knows. Nothing here probes,
   dispatches, or stores; the report is [Keeper_sandbox_remote.report], and
   the operator action is an exhaustive match on its variants. *)

open Keeper_meta_contract

let failure_label = function
  | Keeper_sandbox_remote.Not_sent -> "not_sent"
  | Keeper_sandbox_remote.Local_timeout -> "local_timeout"
  | Keeper_sandbox_remote.Remote_timeout -> "remote_timeout"
  | Keeper_sandbox_remote.Transport_failed -> "transport_failed"
  | Keeper_sandbox_remote.Shim_refused -> "shim_refused"
  | Keeper_sandbox_remote.Trailer_disagreement -> "trailer_disagreement"
;;

(* Who acts, per class. The text is guidance for the keeper reading it; the
   decision of which text is the variant's, never the detail string's. *)
let action_of_failure = function
  | Keeper_sandbox_remote.Not_sent ->
    "The request was not sent, so the command did not run and there is nothing \
     to inspect. The detail names what stopped it: the endpoint could not be \
     reached, did not let this server in, said something else before it was \
     ready, or has a shim this server cannot use. A later Execute asks again. \
     If it fails the same way, repairing the endpoint or its shim is the \
     operator's."
  | Keeper_sandbox_remote.Local_timeout ->
    "The host timed out without a completed shim reply. Whether the payload \
     started or produced effects is unknown; an earlier probe does not prove \
     the lane is currently healthy or establish the endpoint's power state. \
     Inspect the endpoint and reconcile any effects before retrying."
  | Keeper_sandbox_remote.Remote_timeout ->
    "The shim reported that the payload timed out. Partial effects may have \
     occurred; reconcile them before retrying."
  | Keeper_sandbox_remote.Transport_failed ->
    "The lane could not read the shim's answer. The endpoint, authentication, \
     transport, or protocol may be unavailable; this does not establish that \
     the machine is powered off. The operator must inspect the endpoint; if \
     the detail names remote_ssh_version_error, the operator has to replace the \
     shim. A dispatched effect may have happened; inspect it before running it \
     again."
  | Keeper_sandbox_remote.Shim_refused ->
    "The shim reported an error instead of a payload result. It can name a \
     cwd outside its jail, a config it cannot read, a box it could not build, \
     an unavailable child acknowledgement, or a run whose output did not all \
     arrive. This report does not say whether \
     the command started; the call's own result does. When that says the effect \
     is unknown, inspect it before retrying. A path error is yours to fix; a \
     config or box error is the operator's."
  | Keeper_sandbox_remote.Trailer_disagreement ->
    "The transport's exit and the shim's trailer contradict each other. Give the \
     operator the detail; the effects are unknown and must be inspected before \
     another attempt."
;;

(* A failed probe is what the endpoint answered at [at], not a hold on the
   Keeper's next call. That call asks the endpoint again: an OpenSSH Execute
   through its preflight (which reuses only what the endpoint refused, and
   only for ssh_preflight_ttl_sec), any remote Execute through [wire_major]
   while no probe has answered. Its own result is the newer observation
   (#52292). *)
let probe_failed_action =
  "At at_unix the endpoint did not answer a probe: it was unreachable, or its \
   shim spoke a protocol this server does not. This read does not ask again, \
   so it does not say whether that is still true. A later Execute on this \
   endpoint asks again and returns what it finds. If it fails the same way, \
   reaching the endpoint or replacing its shim is the operator's."
;;

(* The lane answered, so the keeper's own work is fine; this
   tells it not to read a later transport failure as its own doing. *)
let other_shim_source_action =
  "The endpoint answers, but its shim was not built from this server's source. \
   The lane still runs with the protocol version the two agreed on. Nothing \
   you run changes it, and the operator repairs it by installing the shim \
   built with this server. The source shown is what the endpoint answered at \
   observed_at_unix; a shim replaced since is not seen until the server asks \
   again."
;;

let unknown_shim_source_action =
  "The endpoint answered, but shim_source and server_source do not both name \
   the source they were built from, so whether the shim is this server's own \
   is not known. The lane still runs with the protocol version the two agreed \
   on. The operator can install the shim built with this server. This is the \
   probe's observation at observed_at_unix."
;;

let report_fields (r : Keeper_sandbox_remote.lane_report) : (string * Yojson.Safe.t) list =
  let probe, probe_action =
    match r.probe with
    | Keeper_sandbox_remote.Probe_not_asked ->
      `Assoc [ "state", `String "not_asked" ], None
    | Keeper_sandbox_remote.Probe_answered
        { major; capabilities; release; source_identity; observed_at; boot } ->
      let source = function
        | Some identity -> `String (Source_identity.to_string identity)
        | None -> `Null
      in
      ( `Assoc
          [ "state", `String "answered"
          ; "protocol_major", `Int (Exec_ssh_protocol.int_of_major major)
          ; "capabilities", `List (List.map (fun c -> `String c) capabilities)
          ; ( "shim_release"
            , match release with
              | Some release -> `String release
              | None -> `Null )
          ; "server_release", `String Build_version.current
          ; "shim_source", source source_identity
          ; "server_source", source Source_identity.current
          ; "observed_at_unix", `Float observed_at
          ; ( "kernel_boot"
            , `Assoc
                [ "id", (match boot.boot_id with Some id -> `String id | None -> `Null)
                ; "comparison", `String (match boot.change with
                    | Boot_unreported -> "unreported" | Boot_first -> "first_observation"
                    | Boot_unchanged -> "unchanged" | Boot_changed -> "changed")
                ; "last_changed_at_unix", (match boot.last_changed_at with
                    | Some at -> `Float at | None -> `Null)
                ; "comparison_scope", `String "same_endpoint_this_server_process"
                ] )
          ; "workspace_continuity", `String "unknown"
          ]
      , (match source_identity, Source_identity.current with
         | Some shim, Some server ->
           if Source_identity.equal shim server then None else Some other_shim_source_action
         | Some _, None | None, (Some _ | None) -> Some unknown_shim_source_action) )
    | Keeper_sandbox_remote.Probe_failed { at; detail } ->
      ( `Assoc
          [ "state", `String "failed"; "at_unix", `Float at; "detail", `String detail ]
      , Some probe_failed_action )
  in
  let last_dispatch, dispatch_action =
    match r.last_dispatch with
    | None -> `Null, None
    | Some (Keeper_sandbox_remote.Payload_finished { at; status }) ->
      ( `Assoc
          [ "outcome", `String "payload_finished"
          ; "at_unix", `Float at
          ; "status", `String (Keeper_sandbox_exec_failure.status_label status)
          ]
      , None )
    | Some (Keeper_sandbox_remote.Dispatch_failed { at; failure; detail }) ->
      ( `Assoc
          [ "outcome", `String "lane_failed"
          ; "at_unix", `Float at
          ; "failure", `String (failure_label failure)
          ; "detail", `String detail
          ]
      , Some (action_of_failure failure) )
  in
  (* A later successful probe does not settle an earlier dispatch's effects.
     An older failed probe, however, no longer describes connectivity if a
     later dispatch finished. Keep the remaining observations independent. *)
  let operator_action =
    let probe_action = match r.probe with
      | Keeper_sandbox_remote.Probe_not_asked | Probe_answered _ -> probe_action
      | Probe_failed { at = probe_at; _ } ->
        (match r.last_dispatch with
         | Some (Keeper_sandbox_remote.Payload_finished { at = dispatch_at; _ })
           when dispatch_at > probe_at -> None
         | Some (Payload_finished _) | Some (Dispatch_failed _) | None -> probe_action) in
    let action = match dispatch_action, probe_action with
      | Some dispatch, Some probe -> Some (dispatch ^ " " ^ probe)
      | Some action, None | None, Some action -> Some action
      | None, None -> None in
    match action with Some action -> `String action | None -> `Null
  in
  [ "lane", `String r.lane
  ; "endpoint", `String r.endpoint
  ; "probe", probe
  ; "last_dispatch", last_dispatch
  ; "operator_action", operator_action
  ]
;;

let json_of_report (r : Keeper_sandbox_remote.lane_report) : Yojson.Safe.t =
  `Assoc (report_fields r)
;;

let with_profile ~(meta : keeper_meta) fields =
  `Assoc
    (( "profile"
     , `String
         (Keeper_types_profile_sandbox.sandbox_profile_to_string meta.sandbox_profile) )
     :: fields)
;;

(* What an unreachable report says next is chosen by these variants, never by
   the detail string. An OpenSSH endpoint is named by declarations, so a
   missing one is the operator's. A microVM guest that the runtime observes
   as not running is started by a turn's next Execute
   ({!Keeper_sandbox_remote_lane.guest_endpoint}); this read cannot start it.
   Any other microVM attach failure is not one that starting the guest
   repairs. *)
type unreachable_endpoint =
  | Declared_endpoint
  | Guest_not_running
  | Guest_unattached

let unreachable_fields = function
  | Declared_endpoint ->
    [ ( "operator_action"
      , `String
          "The lane endpoint cannot be named from its declarations. Correcting \
           the keeper's runtime or endpoint declaration is the operator's." )
    ]
  | Guest_not_running ->
    [ "operator_action", `Null
    ; ( "note"
      , `String
          "The guest is not running. This status read cannot start it; the \
           keeper's next Execute tries to start it and returns any start failure \
           as its own result." )
    ]
  | Guest_unattached ->
    [ ( "operator_action"
      , `String
          "The guest is running or its state could not be read, and the lane \
           could not attach to it; unreachable names what failed. Repairing it \
           is the operator's." )
    ]
;;

let remote_report_fields = function
  | Ok report -> report_fields report
  | Error (detail, unreachable) ->
    [ "lane", `Null
    ; "endpoint", `Null
    ; "probe", `Null
    ; "last_dispatch", `Null
    ; "unreachable", `String detail
    ]
    @ unreachable_fields unreachable
;;

(* The attach failure is a string, so whether starting the guest is the
   repair is asked of the runtime's own observation instead. *)
let microvm_unreachable ~config ~meta =
  match Keeper_turn_sandbox_runtime.microvm_guest_absence_reason ~config ~meta () with
  | Some _ -> Guest_not_running
  | None -> Guest_unattached
;;

let own_lane_fields ~(config : Workspace.config) ~(meta : keeper_meta) =
  match meta.sandbox_profile with
  | Keeper_types_profile_sandbox.Docker ->
    [ "lane", `Null
    ; "endpoint", `Null
    ; "probe", `Null
    ; "last_dispatch", `Null
    ; "operator_action", `Null
    ; ( "note"
      , `String
          "a docker keeper's tree is a shared mount on this host: there is no shim \
           and no remote lane, so an Execute failure is the container's or the \
           payload's" )
    ]
  | Keeper_types_profile_sandbox.Remote_ssh ->
    Keeper_sandbox_ssh.resolve_endpoint
      ~base_path:config.base_path ~keeper_name:meta.name
    |> Result.map (fun endpoint ->
      Keeper_sandbox_ssh.openssh_configuration ~base_path:config.base_path ~endpoint ()
      |> Keeper_sandbox_remote.report_openssh ~keeper_name:meta.name
           ~base_path:config.base_path)
    |> Result.map_error (fun detail -> detail, Declared_endpoint)
    |> remote_report_fields
  | Keeper_types_profile_sandbox.Micro_vm ->
    Keeper_turn_sandbox_runtime.microvm_attached_endpoint ~config ~meta ()
    |> Result.map Keeper_sandbox_remote.report
    |> Result.map_error (fun detail -> detail, microvm_unreachable ~config ~meta)
    |> remote_report_fields
;;

let own_lane ~(config : Workspace.config) ~(meta : keeper_meta) : Yojson.Safe.t =
  with_profile ~meta (own_lane_fields ~config ~meta)
;;

(* What a call that names the endpoint gets, read from its declared channel.
   The managed pool is declared without a note, so a Keeper could not tell its
   name from one more account. *)
let endpoint_kind (endpoint : Exec_ssh_endpoint.t) =
  match endpoint.channel with
  | Exec_ssh_endpoint.Shell -> [ "kind", `String "ssh_account" ]
  | Exec_ssh_endpoint.Firecracker_pool { internet; _ } ->
    [ "kind", `String "firecracker_vm"; "internet", `Bool internet ]
;;

(* The endpoints one of this Keeper's calls can run on: its own and every
   registered endpoint a call may name. Each carries its kind, the operator's
   note and what this process has observed there for this Keeper. Reading the list
   probes nothing, so an endpoint nobody has dispatched to says [not_asked]. *)
let endpoint_list_fields ~(config : Workspace.config) ~(meta : keeper_meta) =
  match
    Keeper_sandbox_ssh.endpoints_for_keeper
      ~base_path:config.base_path
      ~keeper_name:meta.name
  with
  | Error detail -> [ "endpoints", `Null; "endpoints_unavailable", `String detail ]
  | Ok listed ->
    [ ( "endpoints"
      , `List
          (List.map
             (fun (item : Keeper_sandbox_ssh.listed_endpoint) ->
               let report =
                 Keeper_sandbox_ssh.openssh_configuration
                   ~base_path:config.base_path
                   ~endpoint:item.endpoint
                   ()
                 |> Keeper_sandbox_remote.report_openssh ~keeper_name:meta.name
                      ~base_path:config.base_path
               in
               `Assoc
                 ([ "name", `String item.endpoint.Exec_ssh_endpoint.name
                  ; "home", `Bool item.home
                  ; ( "note"
                    , match item.note with
                      | Some note -> `String note
                      | None -> `Null )
                  ]
                  @ endpoint_kind item.endpoint
                  @ report_fields report))
             listed) )
    ]
;;

let handle ~(config : Workspace.config) ~(meta : keeper_meta) ~args:_ : Yojson.Safe.t =
  let listed =
    match meta.sandbox_profile with
    | Keeper_types_profile_sandbox.Remote_ssh -> endpoint_list_fields ~config ~meta
    | Keeper_types_profile_sandbox.Docker | Keeper_types_profile_sandbox.Micro_vm -> []
  in
  with_profile ~meta (own_lane_fields ~config ~meta @ listed)
;;
