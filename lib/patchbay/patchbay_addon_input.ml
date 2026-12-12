module FC = Patchbay_first_class
module S = Patchbay_signal

type origin =
  | Observation of { instance_id : string; sequence : int; output_id : string }
  | Completion
[@@deriving yojson]

type t = { event_id : string; pointer : FC.payload_ref; origin : origin }

let digest_of_parts parts =
  let bytes = String.concat "" (List.map (fun part ->
    Printf.sprintf "%d:%s" (String.length part) part) parts) in
  Agent_core_sha256.(digest_string bytes |> to_hex)

let observation_identity ~instance_id ~sequence ~output_id =
  let seq = string_of_int sequence in
  "pb-addon-out-" ^ digest_of_parts [instance_id; seq; output_id],
  digest_of_parts [instance_id; seq]

let make ~event_id ~(pointer : FC.payload_ref) origin =
  if not (FC.equal_payload_ref_kind pointer.kind Addon_output_ref)
     || List.exists (fun value -> String.trim value = "") [event_id; pointer.id; pointer.revision_digest]
  then Error "invalid Add-on output identity"
  else
    let input = {event_id; pointer; origin} in
    match origin with
    | Completion -> Ok input
    | Observation {instance_id; sequence; output_id} ->
        let expected,revision = observation_identity ~instance_id ~sequence ~output_id in
        if sequence > 0 && String.trim instance_id <> "" && String.trim output_id <> ""
           && event_id = expected && pointer.revision_digest = revision
        then Ok input
        else Error "the Add-on observation does not identify the committed revision"

let observation_output (event : S.trigger_envelope) =
  match event.fact with
  | Addon_output_committed {output_id} ->
      (match event.refs with
       | [pointer] when FC.equal_payload_ref_kind pointer.kind Addon_output_ref
                        && pointer.id = event.subject_key
                        && Result.is_ok (FC.validate_out_jack {owner=event.source;port=Out_addon_output output_id}) ->
           Ok (output_id,pointer)
       | _ -> Error "the Lane observation has no unique output reference")
  | Tool_called _ | Tool_succeeded _ | Tool_failed _ | Turn_closed | Task_created | Task_submitted
  | Task_transitioned _ | Goal_phase_changed _ | Goal_criterion_reviewed | Verification_verdict _
  | Addon_action_completed _ | Fusion_finished _ | Group_all_idle | Patch_stalled _
  | Barrier_released _ | Schedule_tick _ -> Error "expected a committed Lane observation"

let observation ~instance_id ~sequence ~event =
  Result.bind (observation_output event) (fun (output_id,pointer) ->
    make ~event_id:event.event_id ~pointer (Observation {instance_id; sequence; output_id}))

let completion ~(event : S.trigger_envelope) =
  match event.refs with
  | pointer :: _ when S.is_addon_action_terminal event ->
      make ~event_id:event.event_id ~pointer Completion
  | _ -> Error "expected a confirmed Add-on action output"

let to_yojson input =
  `Assoc ["event_id",`String input.event_id; "id",`String input.pointer.id;
          "revision",`String input.pointer.revision_digest; "origin",origin_to_yojson input.origin]

let of_yojson = function
  | `Assoc fields ->
      (match List.sort (fun (a,_) (b,_) -> String.compare a b) fields with
       | ["event_id",`String event_id; "id",`String id; "origin",raw; "revision",`String revision_digest] ->
           Result.bind (origin_of_yojson raw) (make ~event_id ~pointer:{kind=Addon_output_ref; id; revision_digest})
       | _ -> Error "invalid private Add-on input fields")
  | _ -> Error "expected a private Add-on input object"
