module W = Keeper_chat_wire_t

type record = {
  keeper : string;
  request_id : string;
  body : string;
  accepted : bool;
}

module Position_set = Set.Make (struct
  type t = Received_frame.position

  let compare = Received_frame.compare_position
end)

type ended_item =
  | Text_message of string
  | Reasoning_message of string
  | Reasoning of string
  | Tool_call of string

let ended_item_rank = function
  | Text_message _ -> 0
  | Reasoning_message _ -> 1
  | Reasoning _ -> 2
  | Tool_call _ -> 3

let ended_item_id = function
  | Text_message id | Reasoning_message id | Reasoning id | Tool_call id -> id

module Ended_set = Set.Make (struct
  type t = ended_item

  let compare a b =
    match Int.compare (ended_item_rank a) (ended_item_rank b) with
    | 0 -> String.compare (ended_item_id a) (ended_item_id b)
    | order -> order
end)

let ended_item : W.frame -> ended_item option = function
  | Text_message_end item -> Some (Text_message item.message_id)
  | Reasoning_message_end item -> Some (Reasoning_message item.message_id)
  | Reasoning_end item -> Some (Reasoning item.message_id)
  | Tool_call_end item -> Some (Tool_call item.tool_call_id)
  | Run_started _ | Run_finished _ | Run_error _ | Text_message_start _ | Text_message_content _
  | Reasoning_start _ | Reasoning_message_start _ | Reasoning_message_content _ | Tool_call_start _
  | Tool_call_args _ | Messages_snapshot _ | Custom _ ->
    None

type shown = {
  received : Position_set.t;
  ended : Ended_set.t;
}

let nothing_shown = { received = Position_set.empty; ended = Ended_set.empty }

type after_sign_in =
  | First_post_refused
  | Replay_after_lookup of shown

type ending =
  | Finished
  | Not_sent
  | Unconfirmed
  | Other_operation of string
  | Malformed of Received_frame.stream_error

type attempt = {
  since_seq : int option;
  failures : int;
  started : bool;
  journal_frame_arrived : bool;
}

type phase =
  | Looking_up of { failures : int }
  | Streaming of attempt
  | Signed_out
  | Ended of ending

type interruption =
  | Stream_ended
  | Went_quiet
  | Unavailable of int
  | Unreachable of string

type lookup =
  | Known
  | Unknown
  | No_answer of interruption
  | Token_refused
  | Lookup_refused

type input =
  | Frame of Received_frame.t
  | Unrecognized_frame of Received_frame.unrecognized
  | Malformed_event of Received_frame.stream_error
  | Disconnected of interruption
  | Unauthorized
  | Refused
  | Looked_up of lookup

type command =
  | Post of { since_seq : int option; after_ms : int }
  | Look_up of { after_ms : int }
  | Show of W.frame
  | Reload_history
  | Sign_in of after_sign_in
  | End of ending

type t = {
  record : record;
  shown : shown;
  phase : phase;
}

let retry_delays_ms = [ 1_000; 2_000; 4_000; 8_000; 15_000 ]
let retry_steps = Array.of_list retry_delays_ms

let retry_delay_ms ~failures =
  retry_steps.(min (max (failures - 1) 0) (Array.length retry_steps - 1))

let first_attempt = { since_seq = None; failures = 0; started = false; journal_frame_arrived = false }

let submit record =
  ( { record; shown = nothing_shown; phase = Streaming first_attempt },
    [ Post { since_seq = None; after_ms = 0 } ] )

let restore ?(after_sign_in = Replay_after_lookup nothing_shown) record =
  let look_up shown = ({ record; shown; phase = Looking_up { failures = 0 } }, [ Look_up { after_ms = 0 } ]) in
  match after_sign_in with
  | First_post_refused when not record.accepted -> submit record
  | First_post_refused -> look_up nothing_shown
  | Replay_after_lookup shown -> look_up shown

let resume_seq t =
  match Position_set.max_elt_opt t.shown.received with
  | Some position -> position.seq
  | None -> 0

let finish t ending ~after = ({ t with phase = Ended ending }, after @ [ End ending ])

let resume t ~failures ~after_ms =
  let since = resume_seq t in
  ( { t with phase = Streaming { first_attempt with since_seq = Some since; failures } },
    [ Post { since_seq = Some since; after_ms } ] )

(* The server refused this POST after it may have touched the operation.
   Some refusals leave the store's write unknown and want the client to hold
   the operation until it reads it back (keeper_chat_public_error.ml
   [pre_acceptance], Acceptance_unknown); some pass while the server starts
   or stops; and a refused resume says nothing about the operation it names.
   The wire names a refusal only by its code string, so the operation asks
   the server instead. *)
let ask_after_refusal t attempt ~showing =
  let failures = attempt.failures + 1 in
  ({ t with phase = Looking_up { failures } }, showing @ [ Look_up { after_ms = retry_delay_ms ~failures } ])

(* A resume answers at least the event at since_seq while the journal is
   there. The run's end with no journal frame before it means the journal
   may be gone, so the screen can miss frames. *)
let run_ended t attempt frame =
  match attempt.since_seq with
  | Some _ when not attempt.journal_frame_arrived ->
    finish t Finished ~after:[ Show frame; Reload_history ]
  | Some _ | None -> finish t Finished ~after:[ Show frame ]

let is_run_started : W.frame -> bool = function
  | Run_started _ -> true
  | Run_finished _ | Run_error _ | Text_message_start _ | Text_message_content _ | Text_message_end _
  | Reasoning_start _ | Reasoning_message_start _ | Reasoning_message_content _
  | Reasoning_message_end _ | Reasoning_end _ | Tool_call_start _ | Tool_call_args _ | Tool_call_end _
  | Messages_snapshot _ | Custom _ ->
    false

(* The shown set with this frame added, or [None] when the screen already
   showed it. A set of positions, not the largest seen: a frame the server
   failed to journal goes out live only and can come after a larger seq. *)
let add_position shown (position : Received_frame.position option) =
  match position with
  | None -> Some shown
  | Some position ->
    if Position_set.mem position shown.received then None
    else Some { shown with received = Position_set.add position shown.received }

let add_ended_item shown (received : Received_frame.t) =
  match ended_item received.frame with
  | None -> Some shown
  | Some item ->
    if Ended_set.mem item shown.ended then None
    else Some { shown with ended = Ended_set.add item shown.ended }

let receive t (received : Received_frame.t) attempt =
  let attempt =
    {
      attempt with
      journal_frame_arrived = attempt.journal_frame_arrived || Option.is_some received.position;
      started = attempt.started || is_run_started received.frame;
    }
  in
  let t = { t with phase = Streaming attempt } in
  match add_position t.shown received.position with
  | None -> (t, [])
  | Some shown -> (
    match add_ended_item shown received with
    | None -> ({ t with shown }, [])
    | Some shown -> (
      let t = { t with shown } in
      (* RUN_STARTED has no position and comes on every POST; it is shown
         each time, and the screen takes it as the operation's state now
         (queued, running, how many ahead). *)
      match received.frame with
      | Run_started { metadata = Some { masc = { operation_id; _ } }; _ } ->
        (* Byte equality, as the server compares ids. *)
        if String.equal operation_id t.record.request_id then
          ({ t with record = { t.record with accepted = true } }, [ Show received.frame ])
        else finish t (Other_operation operation_id) ~after:[]
      | Run_started { metadata = None; _ } -> (t, [ Show received.frame ])
      | Run_finished _ -> run_ended t attempt received.frame
      | Run_error _ ->
        if attempt.started then run_ended t attempt received.frame
        else
          (* No RUN_STARTED on this POST: the server refused it. *)
          ask_after_refusal t attempt ~showing:[ Show received.frame ]
      | Text_message_start _ | Text_message_content _ | Text_message_end _ | Reasoning_start _
      | Reasoning_message_start _ | Reasoning_message_content _ | Reasoning_message_end _
      | Reasoning_end _ | Tool_call_start _ | Tool_call_args _ | Tool_call_end _ | Messages_snapshot _
      | Custom _ ->
        (t, [ Show received.frame ])))

(* A frame this build cannot read moves the journal on like any other:
   it counts as shown, so a resume neither asks for it again nor stalls
   on it. The app draws nothing for it, as the Swift client. *)
let skip t (unrecognized : Received_frame.unrecognized) attempt =
  let attempt =
    { attempt with journal_frame_arrived = attempt.journal_frame_arrived || Option.is_some unrecognized.position }
  in
  let t = { t with phase = Streaming attempt } in
  match add_position t.shown unrecognized.position with
  | None -> (t, [])
  | Some shown -> ({ t with shown }, [])

let handle t input =
  match (t.phase, input) with
  (* A POST is open. *)
  | Streaming attempt, Frame received -> receive t received attempt
  | Streaming attempt, Unrecognized_frame unrecognized -> skip t unrecognized attempt
  | Streaming _, Malformed_event error -> finish t (Malformed error) ~after:[ Reload_history ]
  | Streaming attempt, Disconnected _ ->
    (* A stream that brought a journal frame made progress, so the count
       starts again. *)
    let failures = if attempt.journal_frame_arrived then 0 else attempt.failures + 1 in
    resume t ~failures ~after_ms:(retry_delay_ms ~failures)
  | Streaming { since_seq = None; started = false; journal_frame_arrived = false; _ }, Unauthorized
    when not t.record.accepted ->
    (* The HTTP authentication gate answered before the first admission. *)
    ({ t with phase = Signed_out }, [ Sign_in First_post_refused ])
  | Streaming _, Unauthorized -> ({ t with phase = Signed_out }, [ Sign_in (Replay_after_lookup t.shown) ])
  | Streaming attempt, Refused -> (
    match attempt.since_seq with
    | None ->
      (* A 4xx on the first POST comes before the server touches the
         operation: it refused the body, the token or the route. *)
      finish t Not_sent ~after:[]
    | Some _ -> ask_after_refusal t attempt ~showing:[])
  | Streaming _, Looked_up _ ->
    (* No lookup is open while a POST is. *)
    (t, [])
  (* Asking whether the server knows the operation. *)
  | Looking_up { failures }, Looked_up Known ->
    (* The count goes on, so a POST refused again after each lookup waits
       longer each time. *)
    resume t ~failures ~after_ms:0
  | Looking_up _, Looked_up Unknown ->
    (* Sending again would start a new turn: the same words twice. *)
    if t.record.accepted then finish t Unconfirmed ~after:[ Reload_history ] else finish t Not_sent ~after:[]
  | Looking_up { failures }, Looked_up (No_answer _) ->
    let failures = failures + 1 in
    ({ t with phase = Looking_up { failures } }, [ Look_up { after_ms = retry_delay_ms ~failures } ])
  | Looking_up _, Looked_up Token_refused -> ({ t with phase = Signed_out }, [ Sign_in (Replay_after_lookup t.shown) ])
  | Looking_up _, Looked_up Lookup_refused ->
    (* The server will not say, so neither sending again nor 「보내지 않음」 is safe. *)
    finish t Unconfirmed ~after:[ Reload_history ]
  | Looking_up _, (Frame _ | Unrecognized_frame _ | Malformed_event _ | Disconnected _ | Unauthorized | Refused) ->
    (* No POST is open while looking up. *)
    (t, [])
  (* Waiting for sign-in; the app restores the record after it. *)
  | Signed_out,
    (Frame _ | Unrecognized_frame _ | Malformed_event _ | Disconnected _ | Unauthorized | Refused | Looked_up _) ->
    (t, [])
  (* Over; the record is gone. *)
  | Ended _,
    (Frame _ | Unrecognized_frame _ | Malformed_event _ | Disconnected _ | Unauthorized | Refused | Looked_up _) ->
    (t, [])
