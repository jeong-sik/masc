open Runtime_claude_error.Shared_json
open Result.Syntax

(* [terminal_reason] on the result frame is the CLI's own enum for why its
   query loop stopped. CLI 2.1.278 groups these three values under its stop
   cause "context_limit". [prompt_too_long] is the API refusing the request.
   [blocking_limit] is the CLI refusing to send it when its token count reaches
   the window minus 3000 tokens, with "Prompt is too long" and no API status.
   [rapid_refill_breaker] stops repeated refills after automatic compaction.
   Every other value leaves this lane's handling unchanged and is kept only
   for the failure line. *)
type terminal_reason =
  | Prompt_too_long
  | Blocking_limit
  | Rapid_refill_breaker
  | Other_terminal_reason of string

let terminal_reason_of_wire = function
  | "prompt_too_long" -> Prompt_too_long
  | "blocking_limit" -> Blocking_limit
  | "rapid_refill_breaker" -> Rapid_refill_breaker
  | wire -> Other_terminal_reason wire
;;

let terminal_reason_to_wire = function
  | Prompt_too_long -> "prompt_too_long"
  | Blocking_limit -> "blocking_limit"
  | Rapid_refill_breaker -> "rapid_refill_breaker"
  | Other_terminal_reason wire -> wire
;;

let startup_failure_reason_of_wire = function
  | "org_config_required_unavailable" -> Runtime_claude_error.Org_config_required_unavailable
  | "org_config_refused" -> Runtime_claude_error.Org_config_refused
  | wire -> Runtime_claude_error.Other_startup_failure wire
;;

let startup_failure_reason_to_wire = function
  | Runtime_claude_error.Org_config_required_unavailable -> "org_config_required_unavailable"
  | Runtime_claude_error.Org_config_refused -> "org_config_refused"
  | Runtime_claude_error.Other_startup_failure wire -> wire
;;

(* The result frame's own session and turn identity, checked before anything
   it carries is taken as this turn's: a frame of another session is a
   protocol error, not this turn's spend. *)
let result_turn_id ~expected_session_id fields =
  let stage = "result message" in
  let* session_id = required_string stage "session_id" fields in
  if session_id <> expected_session_id
  then Runtime_claude_error.session_id_mismatch_error ~stage ~received:session_id ~expected:expected_session_id
  else required_string stage "uuid" fields
;;

type result_header =
  { subtype : string
  ; is_error : bool
  ; startup_failure_reason : Runtime_claude_error.startup_failure_reason option
  }

let parse_result_header fields =
  let stage = "result message" in
  let* subtype = required_string stage "subtype" fields in
  let* is_error = required_bool stage "is_error" fields in
  let* startup_failure_reason =
    optional_string stage "startup_failure_reason" fields
    |> Result.map (fun value ->
      Option.map startup_failure_reason_of_wire (Runtime_claude_frame.non_blank value))
  in
  Ok { subtype; is_error; startup_failure_reason }
;;

(* Claude Code 2.1.332 runs startup gates (org-config check, global config
   validation) before adopting [--resume] into its active session ID, and its
   startup-failure result helper only reads [--session-id] from argv. On a
   resumed launch, a pre-initialize startup failure frame
   ([subtype = "error_during_execution"], [is_error = true], and a non-blank
   [startup_failure_reason]) therefore carries the process's freshly minted
   UUID rather than [expected_session_id] (measured 2026-11-27, #54540).
   Validate the header once here and pass it into [parse_result_body] so the
   fields are not parsed twice; every other start-up result frame -- any
   [Start] or [Start_unsaved] launch, any non-error or non-execution-error
   result, or any frame without a non-blank [startup_failure_reason] -- still
   fails closed on a session mismatch. *)
let startup_result_identity ~session_mode ~expected_session_id fields =
  let stage = "result message" in
  let* session_id = required_string stage "session_id" fields in
  if session_id = expected_session_id
  then
    let* turn_id = required_string stage "uuid" fields in
    let* header = parse_result_header fields in
    Ok (turn_id, header)
  else
    match session_mode with
    | Runtime_claude_turn.Start | Runtime_claude_turn.Start_unsaved ->
      Runtime_claude_error.session_id_mismatch_error ~stage ~received:session_id ~expected:expected_session_id
    | Runtime_claude_turn.Resume _ ->
      let* header = parse_result_header fields in
      (match
         ( String.equal header.subtype "error_during_execution"
         , header.is_error
         , header.startup_failure_reason )
       with
       | true, true, Some _ ->
         let* turn_id = required_string stage "uuid" fields in
         Ok (turn_id, header)
       | false, (true | false), (Some _ | None)
       | true, false, (Some _ | None)
       | true, true, None ->
         Runtime_claude_error.session_id_mismatch_error
           ~stage
           ~received:session_id
           ~expected:expected_session_id)
;;

(* A turn can see several rate-limit events, one window at a time
   (rateLimitType), and a later event of a window replaces what an earlier
   one said about it. An allowed five-hour event therefore does not hide a
   seven-day window that is still rejected. Events without a type all speak
   for one unnamed window.

   The value is newest first, so its head is the turn's last event. Only
   [empty] and [note_rate_limit] build one, so that order holds by
   construction. *)
module Turn_rate_limits : sig
  type t

  val empty : t
  val note_rate_limit : Runtime_claude_turn.rate_limit -> t -> t
  val latest : t -> Runtime_claude_turn.rate_limit option
  val newest_first : t -> Runtime_claude_turn.rate_limit list
end = struct
  type t = Runtime_claude_turn.rate_limit list

  let empty = []

  let note_rate_limit (limit : Runtime_claude_turn.rate_limit) rate_limits =
    limit
    :: List.filter
         (fun (earlier : Runtime_claude_turn.rate_limit) -> not (Runtime_claude_turn.same_window earlier.Runtime_claude_turn.window limit.Runtime_claude_turn.window))
         rate_limits
  ;;

  let latest = function
    | latest :: _ -> Some latest
    | [] -> None
  ;;

  let newest_first rate_limits = rate_limits
end

(* Every rejected window is open again only once the last of them resets.
   A rejected window that stated no reset says nothing about when that is,
   so the answer is unknown. *)
let reopens_at (first : Runtime_claude_turn.rate_limit) rest =
  List.fold_left
    (fun reopens (limit : Runtime_claude_turn.rate_limit) ->
       match reopens, limit.Runtime_claude_turn.resets_at with
       | Some reopens, Some resets_at -> Some (Int.max reopens resets_at)
       | None, (Some _ | None) | Some _, None -> None)
    first.Runtime_claude_turn.resets_at
    rest
;;

(* The one place a blocked turn is told apart. Only a turn that ended in a
   rate-limit refusal is blocked: a 429, or a last event that was rejected.
   A turn whose last event allowed it ends as its result frame says, even
   while an earlier window is still rejected, because that frame is what
   happened to this turn. A refusal with a window whose last event is
   rejected means the account's window is used up. A 429 with no such
   window is a throttle, and nothing says how long it lasts. *)
let quota_block ~api_error_status rate_limits =
  let is_rejected (limit : Runtime_claude_turn.rate_limit) =
    match limit.Runtime_claude_turn.status with
    | Runtime_claude_turn.Rejected -> true
    | Runtime_claude_turn.Allowed | Runtime_claude_turn.Allowed_warning -> false
  in
  let refused =
    Option.equal Int.equal api_error_status (Some 429)
    || Option.exists is_rejected (Turn_rate_limits.latest rate_limits)
  in
  match refused, List.filter is_rejected (Turn_rate_limits.newest_first rate_limits) with
  | false, ([] | _ :: _) -> None
  | true, (first :: rest as rejected) ->
    Some
      (Runtime_claude_turn.Quota_spent
         { resets_at = reopens_at first rest
         ; windows =
             List.map (fun (limit : Runtime_claude_turn.rate_limit) -> limit.Runtime_claude_turn.window) rejected
             |> List.sort Runtime_claude_turn.compare_window
         })
  | true, [] -> Some Runtime_claude_turn.Rate_throttled
;;

type result_phase =
  | Pre_initialize
  | Post_initialize

let parse_result_body ~phase ~header ~rate_limits ~api_error_cause
    ~tool_effect_attempted ~response_emitted ~turn_id ~usage fields =
  let stage = "result message" in
  let { subtype; is_error; startup_failure_reason } = header in
  (* Expose [startup_failure_reason] only before initialize completes so a
     post-dispatch terminal frame can never produce [Startup_refused], while
     [parse_result_header] still validates the field's JSON type in both
     phases. *)
  let startup_failure_reason =
    match phase with
    | Pre_initialize -> startup_failure_reason
    | Post_initialize -> None
  in
  let* api_error_status = Runtime_claude_error.optional_int stage "api_error_status" fields in
  let* api_error_code = optional_string stage "api_error_code" fields in
  let api_error_cause =
    match api_error_code, api_error_cause with
    | Some "oauth_not_allowed_for_organization", (None | Some Runtime_claude_turn.Other_api_error_cause) ->
      Some Runtime_claude_turn.Oauth_org_not_allowed
    | ( (Some _ | None)
      , ( Some
            ( Runtime_claude_turn.Authentication_failed
            | Runtime_claude_turn.Billing_error
            | Runtime_claude_turn.Oauth_org_not_allowed
            | Runtime_claude_turn.Rate_limit
            | Runtime_claude_turn.Other_api_error_cause )
        | None ) ) -> api_error_cause
  in
  let* terminal_reason = optional_string stage "terminal_reason" fields in
  let terminal_reason = Option.map terminal_reason_of_wire terminal_reason in
  let* errors = Runtime_claude_error.optional_string_list stage "errors" fields in
  let result =
    match List.assoc_opt "result" fields with
    | None | Some `Null -> Ok None
    | Some (`String value) -> Ok (Some value)
    | Some _ -> Runtime_claude_error.protocol_error stage "field \"result\" must be a string or null"
  in
  let* result = result in
  (* Under --json-schema the client validates its own answer and re-prompts,
     and [structured_output] carries what passed. The docs say a run can end
     [subtype=success] with the field absent and that this counts as a
     failure, so an absent field is left to the caller's own contract rather
     than silently read as "no schema was asked for". Measured 2026-08-30 in
     this argv shape: a prompt asking for a key the schema forbids came back
     without it, and both fields agreed. Prefer the parsed value anyway --
     the sibling antigravity adapter's narrated text does not agree. *)
  let result =
    match List.assoc_opt "structured_output" fields with
    | None | Some `Null -> result
    | Some value -> Some (Yojson.Safe.to_string value)
  in
  let terminal_failure_detail () =
    (* [terminal_reason] decides whether an overflow is typed as one, and it
       used to be absent from what a reader sees. A live failure carrying
       "Prompt is too long" that did not reach the overflow path was
       indistinguishable from one where the sentence never appeared: both
       printed the same line, and the field that separates them was not in
       it (one keeper, 2026-08-24). Naming it costs one field and answers the
       question the next reader will have.
       [error_during_execution] frames carry their sentences in [errors]
       rather than [result] (and startup refusals add [startup_failure_reason]);
       fall back to [errors] when [result] is absent or blank. *)
    let failure_message =
      match result with
      | Some detail when String.trim detail <> "" -> Some (String.trim detail)
      | Some _ | None ->
        (match errors with
         | [] -> None
         | messages -> Some (String.concat "; " messages))
    in
    Printf.sprintf
      "terminal subtype=%s api_status=%s reason=%s%s%s"
      subtype
      (Option.fold
         ~none:"unknown"
         ~some:string_of_int
         api_error_status)
      (Option.fold ~none:"none" ~some:terminal_reason_to_wire terminal_reason)
      (match startup_failure_reason with
       | Some reason -> " startup_failure=" ^ startup_failure_reason_to_wire reason
       | None -> "")
      (match failure_message with
       | Some detail -> ": " ^ detail
       | None -> "")
  in
  let provider_reported_context_window_exceeded =
    (* The CLI states why its query loop terminated as a typed enum on this
       frame; [prompt_too_long] is the CLI's own promotion of every provider
       context-window rejection (either status, or a 413 naming the window),
       [blocking_limit] is the same verdict reached before sending, and
       [rapid_refill_breaker] reports repeated refills after compaction.
       A frame that carries the verdict is authoritative in both directions,
       like the codex lane's [codexErrorInfo]; a frame without it is not an
       overflow. *)
    match terminal_reason with
    | Some (Prompt_too_long | Blocking_limit | Rapid_refill_breaker) -> true
    | Some (Other_terminal_reason _) | None -> false
  in
  (* A pre-initialize startup refusal carries [startup_failure_reason] and, on
     [Resume], may arrive with a fresh process UUID. Emit [Startup_refused]
     directly before quota or context-overflow promotion so it cannot trigger
     account quota cooldowns or shrink retries and remains statically distinct
     from post-initialize turn observations. *)
  match phase, is_error, startup_failure_reason with
  | Pre_initialize, true, Some reason ->
    Error
      (Runtime_claude_error.Startup_refused
         { reason
         ; api_error_status
         ; detail = terminal_failure_detail ()
         })
  | Pre_initialize, true, None
  | Pre_initialize, false, (Some _ | None)
  | Post_initialize, (true | false), (Some _ | None) ->
    let block =
      match quota_block ~api_error_status rate_limits, api_error_cause with
      | Some Runtime_claude_turn.Rate_throttled, Some (Runtime_claude_turn.Billing_error | Runtime_claude_turn.Oauth_org_not_allowed)
        when is_error && (not tool_effect_attempted) && (not response_emitted) ->
        None
      | ( (Some (Runtime_claude_turn.Quota_spent _ | Runtime_claude_turn.Rate_throttled) | None) as block
        , ( Some
              ( Runtime_claude_turn.Authentication_failed
              | Runtime_claude_turn.Billing_error
              | Runtime_claude_turn.Oauth_org_not_allowed
              | Runtime_claude_turn.Rate_limit
              | Runtime_claude_turn.Other_api_error_cause )
          | None ) ) -> block
    in
    (match block with
     | Some block ->
       Error
         (Runtime_claude_error.Quota_blocked
            { api_error_status
            ; block
            ; tool_effect_attempted
            ; response_emitted
            })
     | None ->
       if is_error && provider_reported_context_window_exceeded
       then
         Error
           (Runtime_claude_error.Context_window_exceeded
              { message = terminal_failure_detail ()
              ; tool_effect_attempted
              ; response_emitted
              })
       else if is_error
       then
         (* [result] or [errors] is the field on this frame that says why the
            turn failed. The prompt-too-long verdict above (typed
            [terminal_reason]) has its own typed path; unrelated 400s and every
            other terminal rejection still retain the provider's sentence instead
            of collapsing to the status code (#28071). *)
         Error
           (Runtime_claude_error.Turn_failed_with_observation
              { detail = terminal_failure_detail ()
              ; api_error_status
              ; api_error_cause
              ; tool_effect_attempted
              ; response_emitted
              })
       else if subtype <> "success"
       then Error (Runtime_claude_error.Turn_failed (Printf.sprintf "terminal subtype=%s" subtype))
       else Ok (turn_id, result, usage))
;;
