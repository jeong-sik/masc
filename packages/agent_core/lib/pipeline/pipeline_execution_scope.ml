open Result_syntax

type turn_authority =
  | Transient of int
  | Durable of Execution_agent_scope.turn

type t =
  { turn : turn_authority
  ; mutable provider : Execution_agent_scope.provider_attempt option
  ; mutable attempt_ordinal : int option
  }

let core_error error = Error.Internal (Execution_agent_scope.error_to_string error)

(* A [Closed Succeeded] turn/provider found at a resume ordinal under a still-open
   run: an idempotent completed boundary. [Open_turn] carries the
   still-open turn (window: crash inside [close_success] after the provider close
   but before the turn close) so the caller can finish that interrupted close;
   [Closed_turn] needs no further journal write (window: crash after the
   turn close but before the root finish). *)
type settled_boundary =
  | Closed_turn of
      { turn : Execution_agent_scope.turn
      ; provider : Execution_agent_scope.provider_attempt
      }
  | Open_turn of
      { turn : Execution_agent_scope.turn
      ; provider : Execution_agent_scope.provider_attempt
      }

type resumed =
  | Fresh
  | Active of t
  | Settled of settled_boundary

let open_turn scope ~ordinal =
  let+ turn = match scope with
  | None -> Ok { turn = Transient ordinal; provider = None; attempt_ordinal = Some 0 }
  | Some scope ->
    (match Execution_agent_scope.resume_turn scope ~ordinal with
     | Error error -> Error (core_error error)
     | Ok (Resume_turn_open turn) -> Ok { turn = Durable turn; provider = None; attempt_ordinal = Some 0 }
     | Ok Resume_turn_absent ->
       Execution_agent_scope.open_turn scope ~ordinal
       |> Result.map (fun turn -> { turn = Durable turn; provider = None; attempt_ordinal = Some 0 })
       |> Result.map_error core_error
     | Ok (Resume_turn_settled _) ->
       (* A fresh turn ordinal must not already be a settled boundary; a collision
          is inconsistent topology rather than reopening durably-settled work. *)
       Error
         (core_error
            (Execution_agent_scope.Resume_topology_mismatch
                  "fresh turn ordinal is already settled"))) in
  Execution_context.flush_bus_observations ();
  turn
;;

let resume_current scope =
  match scope with
  | None -> Ok Fresh
  | Some scope ->
    (match Execution_agent_scope.resume_current_turn scope with
     | Error error -> Error (core_error error)
     | Ok Resume_turn_absent -> Ok Fresh
     | Ok (Resume_turn_settled turn) ->
       (match Execution_agent_scope.resume_provider_attempt turn with
        | Error error -> Error (core_error error)
        | Ok Resume_provider_absent ->
          Error
            (core_error
               (Execution_agent_scope.Resume_topology_mismatch
                  "closed succeeded turn has no provider attempt authority"))
        | Ok (Resume_provider_settled provider) ->
          Ok (Settled (Closed_turn { turn; provider }))
        | Ok (Resume_provider_open _) ->
          Error
            (core_error
               (Execution_agent_scope.Resume_topology_mismatch
                  "closed turn contains an open provider attempt")))
     | Ok (Resume_turn_open turn) ->
       (match Execution_agent_scope.resume_provider_attempt turn with
        | Error error -> Error (core_error error)
        | Ok Resume_provider_absent -> Ok Fresh
        | Ok (Resume_provider_settled provider) ->
          Ok (Settled (Open_turn { turn; provider }))
        | Ok (Resume_provider_open provider) ->
          Ok (Active { turn = Durable turn; provider = Some provider; attempt_ordinal = None })))
;;

let finalize_settled boundary =
  let+ () = match boundary with
  | Closed_turn _ -> Ok ()
  | Open_turn {turn;_} ->
    Execution_agent_scope.close_turn turn Execution_event.Succeeded
    |> Result.map_error core_error in
  Execution_context.flush_bus_observations ()
;;

let settled_turn_ordinal = function
  | Closed_turn {turn;_} | Open_turn {turn;_} -> Execution_agent_scope.turn_ordinal turn
;;

let turn_ordinal t =
  match t.turn with
  | Transient ordinal -> ordinal
  | Durable turn -> Execution_agent_scope.turn_ordinal turn
;;

let record_turn_ready t ~tool_names =
  let+ () = match t.turn with
    | Transient _ -> Ok ()
    | Durable turn -> Execution_agent_scope.record_turn_ready turn ~tool_names
      |> Result.map_error core_error in
  Execution_context.flush_bus_observations ()
;;

let before_provider_attempt t binding =
  match t.turn, t.provider, t.attempt_ordinal with
  | Transient _, _, _ -> Ok ()
  | Durable turn, None, Some ordinal ->
    Execution_agent_scope.open_provider_attempt turn ~ordinal binding
    |> Result.map (fun provider -> t.provider <- Some provider)
    |> Result.map_error core_error
  | Durable _, Some _, _ | Durable _, None, None ->
    Error (core_error (Execution_agent_scope.Resume_topology_mismatch
                         "cannot open a provider attempt at this frontier"))
;;

let provider (t : t) = t.provider

let record_provider_request_provenance (t : t) provenance =
  match t.turn, t.provider with
  | Transient _, None | Durable _, None -> Ok ()
  | Durable _, Some provider ->
    Execution_agent_scope.record_provider_request_provenance provider provenance
    |> Result.map_error core_error
  | Transient _, Some _ ->
    Error (core_error Execution_agent_scope.Invocation_locator_mismatch)
;;

let close_provider_attempt_for_retry (t : t) ~provenance failure =
  match t.turn, t.provider, t.attempt_ordinal with
  | Durable _, Some provider, Some ordinal ->
    let* () = record_provider_request_provenance t provenance in
    let* () =
      Execution_agent_scope.close_provider_attempt provider (Execution_event.Failed failure)
      |> Result.map_error core_error
    in
    t.provider <- None;
    t.attempt_ordinal <- Some (ordinal + 1);
    Execution_context.flush_bus_observations ();
    Ok ()
  | Transient _, _, _ | Durable _, None, _ | Durable _, Some _, None ->
    Error (core_error (Execution_agent_scope.Resume_topology_mismatch
                         "retry requires a live durable provider attempt"))
;;

let record_provider_response (t : t) response =
  let+ () = match t.turn, t.provider with
  | Transient _, None -> Ok ()
  | Durable _, Some provider ->
    Execution_agent_scope.record_provider_response provider response
    |> Result.map_error core_error
  | Transient _, Some _ | Durable _, None ->
    Error
      (core_error
         (Execution_agent_scope.Resume_topology_mismatch
            "provider response has no matching provider attempt authority")) in
  Execution_context.flush_bus_observations ()
;;

let provider_response (t : t) =
  match t.provider with
  | Some provider ->
    Execution_agent_scope.provider_response provider |> Result.map_error core_error
  | None ->
    Error
      (core_error
         (Execution_agent_scope.Resume_topology_mismatch
            "active execution has no provider response authority"))
;;

let invocations_settled (t : t) =
  match t.provider with
  | None -> Ok false
  | Some provider ->
    Execution_agent_scope.provider_invocations_settled provider
    |> Result.map_error core_error
;;

let invocations (t : t) =
  match t.provider with
  | None ->
    Error
      (core_error
         (Execution_agent_scope.Resume_topology_mismatch
            "active execution has no provider invocation authority"))
  | Some provider ->
    Execution_agent_scope.provider_invocations provider |> Result.map_error core_error
;;

let settled_invocations_with_results (t : t) =
  match t.provider with
  | None ->
    Error
      (core_error
         (Execution_agent_scope.Resume_topology_mismatch
            "active execution has no provider invocation authority"))
  | Some provider ->
    Execution_agent_scope.provider_settled_invocations provider
    |> Result.map_error core_error
;;

let settled_invocations boundary =
  match boundary with
  | Closed_turn {provider;_} | Open_turn {provider;_} ->
    Execution_agent_scope.provider_invocations provider |> Result.map_error core_error
;;

let settled_response boundary =
  match boundary with
  | Closed_turn {provider;_} | Open_turn {provider;_} ->
    Execution_agent_scope.provider_response provider |> Result.map_error core_error
;;

let close_success (t : t) =
  let+ () = match t.provider, t.turn with
  | None, Transient _ -> Ok ()
  | Some provider, Durable turn ->
    let* () =
      Execution_agent_scope.close_provider_attempt provider Execution_event.Succeeded
      |> Result.map_error core_error
    in
    Execution_agent_scope.close_turn turn Execution_event.Succeeded
    |> Result.map_error core_error
  | None, Durable _ | Some _, Transient _ ->
    Error (core_error Execution_agent_scope.Invocation_locator_mismatch) in
  Execution_context.flush_bus_observations ()
;;
