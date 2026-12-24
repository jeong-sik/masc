open Result.Syntax
type receipt = { observed_at:float; payload:Yojson.Safe.t; digest:string }
let fields names = function
  | `Assoc fields when List.sort String.compare (List.map fst fields) =
      List.sort String.compare names -> Ok fields
  | _ -> Error "invalid original observer receipt fields"
let content observed_at payload = `Assoc ["observed_at",`Float observed_at;"payload",payload]
let make ~observed_at ~payload =
  let* () = if Float.is_finite observed_at && observed_at >= 0. then Ok ()
    else Error "observer time must be finite and nonnegative" in
  let* payload = Lane_addon_action.canonical payload in
  let* () = match payload with `Assoc _ -> Ok ()
    | _ -> Error "observer payload must be an object" in
  let* encoded = Lane_addon_action.canonical (content observed_at payload) in
  let digest = Lane_addon_store.digest (Yojson.Safe.to_string encoded) in
  Ok {observed_at;payload;digest}
let to_json receipt = `Assoc ["observed_at",`Float receipt.observed_at;
  "payload",receipt.payload;"digest",`String receipt.digest]
let of_json json =
  let* json = Lane_addon_action.canonical json in
  let* fields = fields ["observed_at";"payload";"digest"] json in
  let* observed_at = match List.assoc "observed_at" fields with
    | `Float value -> Ok value | `Int value -> Ok (float_of_int value)
    | `Intlit value -> (try Ok (float_of_string value)
        with Failure _ -> Error "invalid original observer time")
    | _ -> Error "invalid original observer time" in
  let* receipt = make ~observed_at ~payload:(List.assoc "payload" fields) in
  let* expected = Lane_addon_action.canonical (to_json receipt) in
  if Yojson.Safe.equal json expected then Ok receipt
  else Error "original observer receipt digest or time mismatch"
type stage = Request_progress_laws.observer_stage = Registration | Completion
type ('receipt, 'digest) event_of = ('receipt, 'digest) Request_progress_laws.note =
  | Intended of stage * 'receipt
  | Recorded of stage * 'digest
type event = (receipt, string) event_of
type 'receipt publication_of = 'receipt Request_progress_laws.publication =
  | Unobserved
  | Pending of 'receipt
  | Acknowledged of 'receipt
type publication = receipt publication_of
type 'receipt notes_of = 'receipt Request_progress_laws.notes =
  { registration : 'receipt publication_of; completion : 'receipt publication_of }
type t = receipt notes_of
let stage_name = function Registration -> "registration" | Completion -> "completion"
let event_to_json = function
  | Intended (stage,receipt) -> `Assoc ["event",`String ("observer_" ^ stage_name stage ^ "_intended");
      "receipt",to_json receipt]
  | Recorded (stage,digest) -> `Assoc ["event",`String ("observer_" ^ stage_name stage ^ "_recorded");
      "digest",`String digest]
let event_of_json json =
  let* json = Lane_addon_action.canonical json in
  let* kind = match json with
    | `Assoc fields -> (match List.assoc_opt "event" fields with
        | Some (`String value) -> Ok value | _ -> Error "missing observer event")
    | _ -> Error "observer event must be an object" in
  let intended stage =
    let* fields = fields ["event";"receipt"] json in
    let* receipt = of_json (List.assoc "receipt" fields) in Ok (Intended (stage,receipt)) in
  let recorded stage =
    let* fields = fields ["event";"digest"] json in
    match List.assoc "digest" fields with
    | `String digest when String.trim digest<>"" -> Ok (Recorded (stage,digest))
    | _ -> Error "observer acknowledgement requires its original digest" in
  match kind with
  | "observer_registration_intended" -> intended Registration
  | "observer_completion_intended" -> intended Completion
  | "observer_registration_recorded" -> recorded Registration
  | "observer_completion_recorded" -> recorded Completion
  | _ -> Error "unknown observer event"
