(* The refusals that say the request outgrew what carries it: the provider's
   context overflow and the provider's refusal of the request body.
   Each is answered by moving the carried front, never by rotating first: a
   shorter range of the SAME conversation can still answer the same turn.
   Enumerated so a new variant forces a decision here instead of a silent
   [None]. *)
type size_refusal =
  | Context_overflow
  | Body_refused

let size_refusal = function
  | Agent_core.Error.Api (ContextOverflow _) -> Some Context_overflow
  | Agent_core.Error.Api
      (InvalidRequest { reason = Request_body_refused_by_provider _; _ }) -> Some Body_refused
  (* A refusal whose cause agent core does not model names no size. Tool
     schema errors, unsupported parameters and unreadable images arrive
     here too, and a shorter range answers none of them: every retry would
     be another billed request, and the one that passed would hold its cut
     front for every later turn although nothing was too large
     (Retry.invalid_request_reason documents the same contract). The
     refusal stays in hand for the declared-lane walk, which may ask
     another candidate with the same range. A provider whose size refusal
     is prose only reaches here as well: reading the sentence would be a
     string classifier, so its size needs a typed reason at the parse
     boundary before this ladder answers it. *)
  | Agent_core.Error.Api
      ( InvalidRequest
          { reason =
              ( Unknown_invalid_request
              | Unclassified_status _
              | Json_parse_error
              | Attempt_rejected
              | Refusal_body_not_received )
          ; _
          }
      | InputCapacity _
      | RateLimited _
      | Overloaded _
      | ServerError _
      | AuthError _
      | AuthorizationError _
      | PaymentRequired _
      | NotFound _
      | NetworkError _ | Connect_failed _
      | Timeout _ )
  | Agent_core.Error.Provider _
  | Agent_core.Error.Agent _
  | Agent_core.Error.Config _
  | Agent_core.Error.Mcp _
  | Agent_core.Error.Serialization _
  | Agent_core.Error.Io _
  | Agent_core.Error.Orchestration _
  | Agent_core.Error.Media _
  | Agent_core.Error.Internal _
  | Agent_core.Error.Internal_carried _ -> None
;;

let is_size_refusal error = Option.is_some (size_refusal error)

(* Halving needs no token/byte conversion constant: the provider is the
   oracle for whether a view fits. Each retry is a content-free mechanical
   convergence step consulted only after a typed overflow, not a size
   estimate. *)
let default_shrink_capacity ~capacity =
  capacity / 2
;;

let respect_floor capacity = function
  | Some floor -> Int.max capacity floor
  | None -> capacity
;;

module Observation = struct
  type t =
    { next_capacity_bytes : int option
    ; floor_capacity_bytes : int option
    }

  let empty = { next_capacity_bytes = None; floor_capacity_bytes = None }

  let resume ~capacity =
    { next_capacity_bytes = Some (default_shrink_capacity ~capacity)
    ; floor_capacity_bytes = None
    }
  ;;

  let measure_transmitted_history ~capacity ~unbounded_capacity ~measure_message_bytes messages =
    let measured = Runtime_model_input_tail_window.measure_history ~measure_message_bytes messages in
    let rejected_bytes =
      if capacity = unbounded_capacity
      then Runtime_model_input_tail_window.measured_bytes measured
      else capacity
    in
    let next_capacity_bytes =
      Runtime_model_input_tail_window.next_shrink_capacity_bytes
        ~allow_empty_history:true
        ~target_capacity_bytes:(default_shrink_capacity ~capacity:rejected_bytes)
        measured
    in
    let floor_capacity_bytes = Runtime_model_input_tail_window.minimum_capacity_bytes measured in
    { next_capacity_bytes; floor_capacity_bytes }
  ;;

  let retry_capacity ~capacity observation =
    respect_floor
      (Option.value observation.next_capacity_bytes ~default:capacity)
      observation.floor_capacity_bytes
  ;;
end

(* The shrink-retry policy is expressed over an injected [attempt] callback
   so it stays testable without an Eio-backed provider: the official-client
   lanes wire their real attempt for production; tests can inject a canned
   Ok/Error sequence to verify the halving sequence, the walk to the floor,
   and the same-run-retry-authority gate on their own.

   Classifies with [is_size_refusal] above -- the context overflow and the
   provider's refusal of the request body, enumerated exhaustively.
   [same_run_retry_authorized] mirrors the exact same-run authority gate
   [Keeper_turn_driver]'s declared-lane walk applies before rotating
   candidates ([same_run_retry_allowed] / [checkpoint_progress]): a
   shrink retry is a same-run retry too, so it must not fire once AGENT_CORE has
   mutated agent state at a durable checkpoint stage. *)
let retry
      ?(shrink_capacity = fun ~capacity:_ ~default_capacity ->
        default_capacity)
      ?(final_shrink_capacity = fun ~capacity:_ -> None)
      ?(on_memory_capacity_refusal : Keeper_memory_delivery_reprojection.t =
          fun ~refusal:_ -> Ok Keeper_memory_delivery_reprojection.Unchanged)
      ?(on_memory_retry = fun () -> ())
      ~starting_capacity
      ~same_run_retry_authorized
      ~shrink_admits_history
      ~on_shrink_retry
      ~(attempt : capacity:int -> ('ok, Agent_core.Error.t) result)
      ()
  : ('ok, Agent_core.Error.t) result
  =
  let rec go ~capacity ~shrink_attempt =
    match attempt ~capacity with
    | Ok _ as ok -> ok
    | Error error as failed ->
      if is_size_refusal error && same_run_retry_authorized ()
      then (
        match on_memory_capacity_refusal ~refusal:error with
        | Error _ -> failed
        | Ok Keeper_memory_delivery_reprojection.Reprojected ->
          on_memory_retry ();
          go ~capacity ~shrink_attempt
        | Ok Keeper_memory_delivery_reprojection.Unchanged ->
        let default_capacity =
          default_shrink_capacity ~capacity
        in
        let ordinary_capacity =
          shrink_capacity ~capacity ~default_capacity
        in
        (* History retries end when no strictly smaller view exists. A lane that has measured its floor names it
           through [final_shrink_capacity]; once the ordinary target would
           reach or pass that floor, the floor itself is the next attempt,
           and its refusal is the floor verdict. Measured 2026-09-05 on
           keeper geek-scout: a 4.1 MB history against a 128k-token model was
           refused at 1.9 MB, 507 KB and 498 KB and then committed as
           [Bootstrap_floor_exceeded] with 79 messages still attached; the
           floor had never been asked, and the keeper sat on an operator
           recovery it could have walked out of in two more attempts. *)
        let shrunk_capacity =
          respect_floor ordinary_capacity (final_shrink_capacity ~capacity)
        in
        (* Halving is a bet that the same request fits once less history
           rides along. The bet is void when the part that cannot be cut --
           tool schemas, system prompt, and the unmeasured-field allowance --
           already fills the smaller capacity: every atom would be dropped and
           the window would still refuse, one size lower. #31684 measured that
           on a live keeper: a 469638-byte reserve against capacities of
           131072 then 65536, three refusals per turn, none of which could
           have succeeded. Returning the original failure here hands the turn
           to the declared-lane walk. *)
        if shrunk_capacity >= capacity
           || not (shrink_admits_history ~capacity:shrunk_capacity)
        then failed
        else (
          on_shrink_retry
            ~shrink_attempt:(shrink_attempt + 1)
            ~previous_capacity:capacity
            ~capacity:shrunk_capacity;
          go
            ~capacity:shrunk_capacity
            ~shrink_attempt:(shrink_attempt + 1)))
      else failed
  in
  go ~capacity:starting_capacity ~shrink_attempt:0
;;
