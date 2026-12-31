(* Newest first. *)
type t = Keeper_sandbox_remote.execution_observation list Atomic.t

let create () = Atomic.make []

let record receipts receipt =
  Lockfree_atomic.update receipts (fun receipts -> receipt :: receipts)
;;

let all receipts = List.rev (Atomic.get receipts)

type mark = int

let mark receipts = List.length (Atomic.get receipts)
let since receipts mark = List.drop mark (all receipts)

type command_observation =
  | Command_result_observed
  | Command_request_not_sent
  | Command_refused of string
  | Command_effect_unknown

(* How far the run got, by the shim's own receipt. A shim error alone does not
   say: it also reports output the shim could not deliver after the program
   ran. *)
let program_never_started = function
  | Exec_ssh_protocol.Refused
  | Exec_ssh_protocol.Refused_socket
  | Exec_ssh_protocol.Refused_write
  | Exec_ssh_protocol.Setup_failed
  | Exec_ssh_protocol.Exec_failed -> true
  | Exec_ssh_protocol.Sandbox_applied
  | Exec_ssh_protocol.Child_ack_unavailable -> false
;;

(* A failed stage whose request was not sent, or that the shim refused before
   its program started, is pre-effect only when no other stage in this dispatch
   might have run. A missing optional receipt can coexist with a valid process
   trailer and is not a transport failure. *)
let command_observation receipts =
  let refusal, not_sent, unknown, other =
    List.fold_left (fun (refusal, not_sent, unknown, other) -> function
      | Keeper_sandbox_remote.Execution_unavailable
          (Request_not_sent | Request_withheld_at_deadline | Connection_not_ready) ->
        refusal, true, unknown, other
      | Execution_observed
          ( { Exec_ssh_protocol.boundary; _ }
          , { Exec_ssh_protocol.shim_error = Some reason; _ } )
        when program_never_started boundary -> Some reason, not_sent, unknown, other
      | Execution_unavailable (Transport_unavailable _ | Shim_refused_without_receipt)
      | Execution_observed (_, { Exec_ssh_protocol.shim_error = Some _; _ }) ->
        refusal, not_sent, true, other
      | Execution_unavailable (Peer_receipt_missing | Invalid_receipt _)
      | Execution_observed _ -> refusal, not_sent, unknown, true)
      (None, false, false, false) receipts
  in
  if unknown || (other && (not_sent || Option.is_some refusal))
  then Command_effect_unknown
  else (
    match refusal with
    | Some reason -> Command_refused reason
    | None -> if not_sent then Command_request_not_sent else Command_result_observed)
;;

let evidence_field receipts =
  ( "shim_execution_evidence"
  , `Assoc
      [ "status", `String (match receipts with [] -> "not_observed" | _ :: _ -> "recorded")
      ; ( "receipts"
        , `List (List.map Keeper_sandbox_remote.execution_observation_to_yojson receipts) )
      ] )
;;

(* The usual shell receipt: an effect the shim ran inside the sandbox it
   applied, with no shim error. Every mode, boundary and unavailable reason is
   named so a new one has to be placed here. *)
let is_ordinary_effect = function
  | Keeper_sandbox_remote.Execution_unavailable
      ( Keeper_sandbox_remote.Request_not_sent
      | Keeper_sandbox_remote.Request_withheld_at_deadline
      | Keeper_sandbox_remote.Connection_not_ready
      | Keeper_sandbox_remote.Transport_unavailable _
      | Keeper_sandbox_remote.Peer_receipt_missing
      | Keeper_sandbox_remote.Invalid_receipt _
      | Keeper_sandbox_remote.Shim_refused_without_receipt ) -> false
  | Keeper_sandbox_remote.Execution_observed
      ({ Exec_ssh_protocol.mode; boundary }, trailer) ->
    let ran_as_effect =
      match mode with
      | Exec_ssh_protocol.Effect | Exec_ssh_protocol.Terminal -> true
      | Exec_ssh_protocol.Observe | Exec_ssh_protocol.Guest_local -> false
    in
    let applied =
      match boundary with
      | Exec_ssh_protocol.Sandbox_applied -> true
      | Exec_ssh_protocol.Setup_failed
      | Exec_ssh_protocol.Exec_failed
      | Exec_ssh_protocol.Child_ack_unavailable
      | Exec_ssh_protocol.Refused
      | Exec_ssh_protocol.Refused_socket
      | Exec_ssh_protocol.Refused_write -> false
    in
    ran_as_effect && applied && Option.is_none trailer.Exec_ssh_protocol.shim_error
;;

type shim_route =
  | No_shim
  | Shim_backed

let model_fields ~shim_route receipts =
  match shim_route, receipts with
  | No_shim, [] -> []
  | (No_shim | Shim_backed), [ receipt ] when is_ordinary_effect receipt -> []
  | Shim_backed, [] -> [ evidence_field receipts ]
  | (No_shim | Shim_backed), ([ _ ] | _ :: _ :: _) -> [ evidence_field receipts ]
;;
