module Exact = Agent_core.Exact_output
module Addon = Lane_addon_exact
module Failure = Exact_lane_failure
module Registry = Runtime_exact_output_registry
module Receipt = Keeper_exact_walk_receipt
module Slots = Exact_lane_slots
module Standing = Runtime_candidate_standing
module Oneshot = Keeper_lane_cli_oneshot

(* What one tried slot said. Every slot the call reached leaves one. *)
type slot_failure =
  { slot : string
  ; failure : Failure.t
  ; detail : string
  }

let failures_text failures =
  String.concat "; " (List.map (fun { slot; detail; failure = _ } -> slot ^ ": " ^ detail) failures)

let may_pass = function
  | Failure.Transient | Failure.Auth_refused | Failure.Configuration_refused -> true
  | Failure.Input_refused _ | Failure.Output_unusable | Failure.Output_limit -> false

let input_refusal = function
  | Failure.Request_body -> Addon.Request_body_refused
  | Failure.Invalid_request -> Addon.Invalid_request
  | Failure.Context_overflow -> Addon.Context_overflow
  | Failure.Input_capacity -> Addon.Input_capacity

(* [stays_open] (proofs/runtime_standing) decides whether the request ends. A
   refusal that may pass outranks one that cannot: the slot that refused for
   now may answer on the next trigger. Among those, the reason shown is the
   one most likely to clear by itself. An input refusal ends the request only
   when no slot may still pass, with the kind [Failure.ending_input_refusal]
   chooses; [invalid_output] only when every slot answered. *)
let ending failures =
  let has failure = List.exists (fun f -> f.failure = failure) failures in
  if Runtime_standing_laws.Walk.stays_open (fun f -> may_pass f.failure) failures
  then
    Addon.Call_refused
      (match failures with
       (* A walk that reached no slot leaves no evidence about the input or the
          answer, so it cannot end the request. *)
       | [] -> Addon.Provider_configuration_refused { detail = "no slot the request can use reported an outcome" }
       | _ :: _ ->
         let detail = failures_text failures in
         if has Failure.Transient then Addon.Provider_unavailable { detail }
         else if has Failure.Configuration_refused then Addon.Provider_configuration_refused { detail }
         else Addon.Provider_auth_refused { detail })
  else
    match Failure.ending_input_refusal (List.map (fun f -> f.failure) failures) with
    | Some kind -> Addon.Call_ended (Addon.Input_refused (input_refusal kind))
    | None ->
      let detail = failures_text failures in
      if has Failure.Output_limit then Addon.Call_ended (Addon.Output_limit_reached {detail})
      else Addon.Call_ended (Addon.Invalid_output { detail })

let raw_excerpt = Keeper_exact_flow_detail.raw_response_excerpt

let usage_of_api (usage : Agent_core.Types.api_usage) =
  { Addon.input_tokens = usage.input_tokens; output_tokens = usage.output_tokens }

(* The candidate a walk binds a slot under. The walk's flow and
   [skip_size_refused] read the same target identity from it. *)
let flow_candidate (slot : Registry.selected_slot) =
  Exact.make_flow_candidate ~id:slot.slot_id ~admitted_target:slot.admitted_target

(* What one slot's flow said. Its one candidate is the slot. *)
let flow_failures ~slot_id (error : (string, string) Exact.validated_flow_error) =
  let rejected =
    List.map (fun (receipt : string Exact.semantic_rejection_receipt) ->
      { slot = slot_id; failure = Failure.Output_unusable
      ; detail = "the answer does not match the declared schema: " ^ receipt.rejection })
  in
  match error with
  | Exact.Flow_semantic_candidates_exhausted { rejections; evidence = _ } ->
    rejected (rejections.first :: rejections.rest)
  | Exact.Flow_execution_terminal { cause; prior_rejections } ->
    rejected prior_rejections
    @ [ (match cause with
         | Exact.Flow_exact_execution_failed { candidate = _; cause = error; evidence = _ } ->
           { slot = slot_id; failure = Failure.execution error.cause
           ; detail = Exact.execution_error_to_string ~raw_response_to_string:raw_excerpt error }
         | Exact.Flow_candidates_exhausted { rejection; evidence = _ } ->
           { slot = slot_id; failure = Failure.candidate rejection
           ; detail = Exact.candidate_rejection_to_string rejection }
         | Exact.Flow_attempt_already_started _ | Exact.Flow_attempt_start_failed _
         | Exact.Flow_measurement_start_failed _ | Exact.Flow_before_measurement_dispatch_callback_failed _
         | Exact.Flow_measurement_terminal_callback_failed _ | Exact.Flow_before_dispatch_callback_failed _
         | Exact.Flow_before_advance_callback_failed _ ->
           (* Bookkeeping that stopped this flow says nothing about the
              provider or the input. *)
           { slot = slot_id; failure = Failure.Transient
           ; detail = Exact.flow_execution_error_to_string ~callback_error_to_string:Fun.id
                 ~raw_response_to_string:raw_excerpt cause }) ]

let cli_failure runtime_id failure =
  { slot = runtime_id; failure = Failure.cli_failure failure; detail = Oneshot.failure_to_string failure }

let slot_failures = function
  | Slots.Http_failed { slot_id; error } -> flow_failures ~slot_id error
  | Slots.Http_unfit { slot_id; reason } ->
    [ { slot = slot_id; failure = Failure.Configuration_refused; detail = reason } ]
  | Slots.Cli_failed { runtime_id; failure } -> [ cli_failure runtime_id failure ]
  | Slots.Cli_rejected { runtime_id; rejection } ->
    [ cli_failure runtime_id (Oneshot.Invalid_domain_output { runtime_id; detail = rejection }) ]
  (* A request one prompt cannot keep skips its CLI slots (RFC
     exact-lane-walks-one-slot-list 3.4). The receipt records the slot as
     unfit; it neither keeps the request open nor ends it. *)
  | Slots.Cli_unfit { runtime_id = _ } -> []
  | Slots.Cli_seats_unpublished { runtime_id; provider_id } ->
    [ { slot = runtime_id; failure = Failure.Configuration_refused
      ; detail = "its account " ^ provider_id ^ " published no seats" } ]

(* A slot passed without a call leaves the request open, as a slot that
   refused for its account's rest would (RFC-exact-lane-waits-for-a-stated-reset
   R5, RFC-exact-lane-walks-one-slot-list 3.7): it may pass once its time
   comes or its seat frees, so [ending] keeps the request open even if every
   called slot refuses the input. An exhausted walk passes only held slots so;
   a walk that stopped also passes the full ones ahead of the slot it stopped
   at. *)
let ruled_out_failures = function
  | Exact_lane_walk.Held { slot; until } ->
    [ { slot = Slots.id slot; failure = Failure.Transient
      ; detail = "not called: its provider stated it waits until "
                 ^ Standing.provider_hold_until_text until } ]
  | Exact_lane_walk.Failed { slot = _; failure } -> slot_failures failure

let passed_failures = function
  | Exact_lane_walk.Ruled_out slot -> ruled_out_failures slot
  | Exact_lane_walk.Seats_full slot ->
    [ { slot = Slots.id slot; failure = Failure.Transient
      ; detail = "not called: every seat of its account was taken" } ]

(* A turn redirected after dispatch ends the guarded request on that
   client. Other stops keep the original flow or recording failure. *)
let stopped_outcome ~slot ~passed (stop : (_, _, Slots.no_wait_end) Slots.stop) =
  let finish last = ending (List.concat_map passed_failures passed @ last) in
  match stop with
  | Slots.Cli_rerouted _ -> Addon.Call_ended (Addon.Input_refused Addon.Guarded_turn_rerouted)
  | Slots.Http_unstartable { slot_id; reason } ->
    finish [ { slot = slot_id; failure = Failure.Transient; detail = reason } ]
  | Slots.Http_stopped { slot_id; error } -> finish (flow_failures ~slot_id error)
  | Slots.Record_failed detail -> finish [ { slot = Slots.id slot; failure = Failure.Transient; detail } ]
  | Slots.Wait_ended _ -> .

(* The fingerprint a walk binds this slot's target under. *)
let slot_target_fingerprint (slot : Registry.selected_slot) =
  match flow_candidate slot with
  | Ok candidate ->
    Some (Exact.target_identity_fingerprint (Exact.flow_candidate_identity candidate).Exact.target_identity)
  | Error Exact.Blank_flow_candidate_id -> None

(* RFC-exact-request-skips-a-slot-that-refused-its-input 3.2. While a slot is
   held the walk cannot end the request as an input refusal. An HTTP slot
   whose provider refused this request for its size is left out of such a
   walk when its id and target are the ones that refused. The request body is
   the same, so the slot answers differently only when something outside its
   id and target changed: the lane's output limit or thinking, a credential,
   a limit its provider raised. Such a change reaches the slot when no slot
   is held (section 9, D1). With no held slot nothing is left out, so a walk
   that ends the request without an answer sent to every slot and carries
   each refusal in its own receipt. A held slot is never left out: it is
   walked as held. *)
let skip_size_refused ~size_refused (order : Slots.t Standing.exact_order) =
  match order.held with
  | [] -> []
  | _ :: _ ->
    let refused (slot : Registry.selected_slot) =
      match slot_target_fingerprint slot with
      | None -> false
      | Some target ->
        List.exists
          (fun (refusal : Receipt.http_slot) ->
             String.equal refusal.slot_id slot.slot_id
             && String.equal refusal.target_fingerprint target)
          size_refused
    in
    List.filter_map
      (function
        | Slots.Http_slot slot -> if refused slot then Some slot.slot_id else None
        | Slots.Cli_slot _ -> None)
      order.walk

(* A one-shot client has one position for its pictures. Only a single user
   turn can retain that association. Scan the full history for HTTP image
   requirements even when an assistant turn has already ruled out CLI. *)
type input =
  | Prompt of { text : string; images : Fusion_official_client.image_input list }
  | Conversation
  | Picture_conversation

let input_of_messages messages =
  let rec read texts = function
    | [] ->
      (match texts with
       | Some acc -> Prompt { text = String.concat "\n\n" (List.rev acc); images = [] }
       | None -> Conversation)
    | Addon.User { text; images = [] } :: rest ->
      read (Option.map (fun acc -> text :: acc) texts) rest
    | Addon.Assistant _ :: rest -> read None rest
    | Addon.User { images = _ :: _; text = _ } :: _ -> Picture_conversation
  in
  match messages with
  | [ Addon.User { text; images } ] ->
    let image (item : Addon.image) : Fusion_official_client.image_input =
      { media_type = item.media_type; base64_data = item.data }
    in
    Prompt { text; images = List.map image images }
  | [] | [ Addon.Assistant _ ] | _ :: _ :: _ -> read (Some []) messages

(* A text-only target cannot judge a picture. Leave it out before ordering
   seats or reading holds, so its local admission refusal cannot terminate
   the request as invalid input. As for assistant history, the walk itself
   records CLI slots as unfit. The receipt names excluded HTTP slots. *)
let order_at ~now ~size_refused input slots =
  let usable, excluded = List.fold_right (fun slot (kept, omitted) ->
    match input, slot with
    | (Prompt { images = _ :: _; _ } | Picture_conversation), Slots.Http_slot slot when
        not (Exact.projection_target slot.admitted_target).capabilities.supports_image_input ->
      kept, slot.slot_id :: omitted
    | Prompt { images = _ :: _; _ }, Slots.Cli_slot { runtime; _ }
      when not (Option.fold ~none:false ~some:(fun runtime ->
        Runtime_agent.runtime_accepts_image_input ~runtime) runtime) -> kept, omitted
    | (Conversation | Picture_conversation), Slots.Cli_slot _ -> kept, omitted
    | Prompt _, Slots.Cli_slot _ | _, Slots.Http_slot _ -> slot :: kept, omitted)
    slots ([], []) in
  let order =
    Standing.order_exact ~now ~quota_scope_of:Slots.quota_scope_of
      ~candidate_backpressure_of:Slots.candidate_backpressure_of usable
  in
  order, excluded @ skip_size_refused ~size_refused order

let provider_message message =
  let open Llm_provider.Types in
  match message with
  | Addon.Assistant text -> make_message ~role:Assistant [ text_block text ]
  | Addon.User { text; images } ->
    let image (item : Addon.image) =
      Image { source = Base64 item.data; media_type = item.media_type }
    in
    make_message ~role:User (text_block text :: List.map image images)

let call ~before_dispatch ~after_failed_call ~admission_class ~cli_runner ~base_path ~slots ~size_refused
    ~schema ~input (request : Addon.request) ~validate =
  let requirement = Exact.make_output_requirement ~schema ~minimum_guarantee:Exact.Json_syntax in
  let messages =
    Option.to_list
      (Option.map
         (fun system -> Llm_provider.Types.make_message ~role:System [ Llm_provider.Types.text_block system ])
         request.system)
    @ List.map provider_message request.messages
  in
  match Eio_context.get_net_opt (), Eio_context.get_clock_opt () with
  | None, _ | _, None ->
    let detail = "the server execution context is unavailable" in
    { Addon.outcome = Addon.Call_refused (Addon.Provider_unavailable { detail })
    ; receipt = Receipt.not_walked ~declared:slots ~excluded:[] ~detail }
  | Some net, Some clock ->
    (* Recheck holds as the walk starts. A hold that ended since the runner
       checked the lane no longer excludes a size-refused target. *)
    let _order, skipped =
      order_at ~now:(Eio.Time.now clock) ~size_refused input slots
    in
    let walked = List.filter (fun slot -> not (List.mem (Slots.id slot) skipped)) slots in
    let guard dispatch = Eio.Fiber.check (); before_dispatch dispatch in
    let cli_request, cli_images =
      match input with
      | Prompt {text; images} ->
        Some { Slots.system_prompt = Option.value request.system ~default:""; prompt = text }, images
      | Conversation | Picture_conversation -> None, []
    in
    let cli_model_guard = match request.route_guard with
      | None -> None
      | Some guard -> Some (Slots.guard_cli_model guard.model)
    in
    let runner = Option.map (fun run ->
      let on_refusal id cause =
        Option.iter (fun guard -> Slots.note_model_refusal guard id cause) cli_model_guard in
      run ~images:cli_images ~on_refusal) cli_runner
    in
    let result =
      Slots.walk ?runner ?cli_model_guard ~net ~clock ~base_dir:base_path ~admission_class ~messages ~requirement
        ~cli_request ~cli_images
        ~before_measurement_dispatch:(fun _ -> guard Addon.Measurement)
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> guard Addon.Generation)
        ~validate_http:(fun success ->
          match validate (Exact.flow_success_output success).output with
          | Ok output -> Exact.Accept output
          | Error detail -> Exact.Reject_and_advance detail)
        ~validate_cli:validate
        ~before_cli_visit:(fun ~runtime_id:_ -> guard Addon.Generation)
        ~on_failed:(fun ~failed -> after_failed_call (failures_text (slot_failures failed)); Ok ())
        ~on_advance:(fun ~failed:_ ~next:_ -> Eio.Fiber.check (); Ok ())
        walked
    in
    let receipt =
      match Receipt.of_walk ~callback_error_to_string:Fun.id ~rejection_to_string:Fun.id
              ~declared:slots ~excluded:skipped result with
      | Ok receipt -> receipt
      | Error detail -> invalid_arg ("invalid original Addon walk: " ^ detail)
    in
    let outcome =
      match result with
      | Exact_lane_walk.Answered { slot = _; value = Slots.Http_answered { slot_id; success }; passed = _ } ->
        Addon.Call_ended
          (Addon.Answered
             { output = success.accepted; slot = slot_id
             ; usage = Option.map usage_of_api (Exact.flow_success_output success.transport_success).usage })
      | Exact_lane_walk.Answered { slot = _; value = Slots.Cli_answered { runtime_id; accepted }; passed = _ } ->
        Addon.Call_ended (Addon.Answered { output = accepted; slot = runtime_id; usage = None })
      | Exact_lane_walk.Exhausted _ when
          request.unconfigured = Addon.Refuse_when_unconfigured &&
          slots <> [] && Option.fold ~none:false
            ~some:(fun guard ->
              List.for_all (fun slot -> Slots.selection_unavailable guard (Slots.id slot)) slots)
            cli_model_guard ->
        (* A held account or a transient error leaves at least one ID
           unaccounted for. Such requests retain their normal wait. *)
        Addon.Call_ended (Addon.Input_refused Addon.Guarded_model_unavailable)
      | Exact_lane_walk.Exhausted { passed; standing = _ } -> ending (List.concat_map ruled_out_failures passed)
      | Exact_lane_walk.Stopped { slot; stop; passed } -> stopped_outcome ~slot ~passed stop
    in
    { Addon.outcome; receipt }

let resolve ~lane_key =
  match Registry.current () with
  | Error error -> Error (Addon.Lane_registry_unavailable { detail = Registry.publication_error_to_string error })
  | Ok registry ->
    match Registry.resolve_lane registry ~lane_id:lane_key with
    | Error (Registry.Exact_lane_unconfigured _) -> Error Addon.Lane_unconfigured
    | Error (Registry.Exact_lane_off _) -> Error Addon.Lane_off
    | Error (Registry.No_admitted_lane_slots _) -> Error Addon.No_admitted_slots
    | Ok { Registry.slots = [] } -> Error Addon.No_admitted_slots
    | Ok resolved -> Ok resolved

(* The earliest stated time when no slot the request can use may be called
   now. The order keeps every such slot in [walk] or [held], and
   [skip_size_refused] leaves a slot out only beside a held one, so an empty
   walk has a held slot unless the request can use no slot of the lane. Then
   nothing is held, and the walk passes the slots it cannot use. *)
let every_slot_held ~skipped (order : Slots.t Standing.exact_order) =
  match List.filter (fun slot -> not (List.mem (Slots.id slot) skipped)) order.walk, order.held with
  | _ :: _, _ | [], [] -> None
  | [], (_, first) :: rest -> Some (List.fold_left (fun earliest (_, until) -> Float.min earliest until) first rest)

(* Compare the same frozen targets that the walk will dispatch. A second
   catalog lookup could instead attest a model installed after admission. *)
let route_matches guard slots =
  match guard with
  | None -> true
  | Some (guard : Addon.route_guard) ->
    let same_model = function
      | Slots.Http_slot slot ->
        String.equal guard.model (Exact.admitted_target_binding slot.admitted_target).model_id
      | Slots.Cli_slot { runtime = Some runtime; _ } ->
        Option.equal String.equal (Some guard.model) (Runtime_execution.model_id runtime.execution)
      | Slots.Cli_slot { runtime = None; _ } -> false
    in
    let same_slots ids = List.equal String.equal ids (List.map Slots.id slots) in
    Option.fold ~none:true ~some:same_slots guard.slots && List.for_all same_model slots

let runner_with ~cli_runner ~base_path : Addon.runner =
  fun ~before_dispatch ~after_failed_call ~admission_class ~lane_key ~schema ~size_refused request ->
  Result.bind (resolve ~lane_key) (fun resolved ->
    let slots = Slots.of_resolved_lane resolved in
    let open Result.Syntax in
    let* () =
      if route_matches request.route_guard slots then Ok () else Error Addon.No_admitted_slots
    in
    let input = input_of_messages request.messages in
    let call ~validate =
      call ~before_dispatch ~after_failed_call ~admission_class ~cli_runner ~base_path ~slots ~size_refused
        ~schema ~input request ~validate
    in
    match Eio_context.get_clock_opt () with
    (* [call] reports the missing execution context. *)
    | None -> Ok call
    | Some clock ->
      let order, skipped =
        order_at ~now:(Eio.Time.now clock) ~size_refused input slots
      in
      (match every_slot_held ~skipped order with
       | Some until -> Error (Addon.Every_slot_held { until })
       | None -> Ok call))

let runner ~base_path = runner_with ~cli_runner:None ~base_path
(* No carried package checks its answers or its dispatch: the schema check is
   the only one. *)
let authorize_request ~base_path:_ ~store:_ ~declaration_id:_ ~package:_ _request =
  Ok {Addon.admission_class=Standalone_lane.admission_class_of_caller Lane_addon;
      validate_output=(fun _ -> Ok ()); before_dispatch=(fun () -> Ok ()); with_execution=(fun run -> run ())}

module For_testing = struct
  let runner_with_selection ~base_path ~cli_runner = runner_with ~cli_runner:(Some cli_runner) ~base_path
  let runner_with_images ~base_path ~cli_runner =
    runner_with_selection ~base_path ~cli_runner:(fun ~images ~on_refusal:_ -> cli_runner ~images)
  let runner ~base_path ~cli_runner =
    runner_with_images ~base_path ~cli_runner:(fun ~images:_ -> cli_runner)
end
