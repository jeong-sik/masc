module A = Patch_walk_answer_store
module J = Patch_walk_store_json
module K = Patch_walk_key
module I = Patch_walk_incarnation
module L = Patch_walk_laws
module N = Patch_walk_names

let ( let* ) = Result.bind

let schema_version = 1

type input =
  { subject_key : string
  ; text : string
  }

let input_rev { subject_key; text } = K.digest_fields [ subject_key; text ]

type claim =
  { policy : K.policy
  ; input : input
  ; claimed_at : float
  }

type walk_result =
  | Answered of A.answer_ref
  | Answered_reviewed of A.answer_ref
  | Blocked of L.block_reason
  | Failed of L.failure

type recipient =
  { recipient : string
  ; status : L.recipient_status
  }

type settlement =
  { result : walk_result
  ; wiring_rev : string
  ; settled_at : float
  }

type stage =
  | Claimed of { incarnation : I.t }
  | Settled of { settlement : settlement; recipients : recipient list }
  | Emitted of
      { settlement : settlement
      ; recipients : recipient list
      ; emitted_at : float
      }

type t =
  { key : K.t
  ; claim : claim
  ; stage : stage
  }

let law_of_stage = function
  | Claimed _ -> L.Receipt_claimed
  | Settled _ -> L.Receipt_settled
  | Emitted _ -> L.Receipt_emitted

let answered (answer : A.answer) =
  match answer.review with
  | A.Unreviewed -> Answered answer.answer_ref
  | A.Passed -> Answered_reviewed answer.answer_ref

let outcome = function
  | Answered r -> L.Answered r
  | Answered_reviewed r -> L.Answered_reviewed r
  | Blocked reason -> L.Blocked reason
  | Failed failure -> L.Failed failure

let port result = L.outcome_port (outcome result)
let answer_of result = L.outcome_draft (outcome result)
let statuses recipients = List.map (fun r -> r.status) recipients

let receipts_dir ~masc_dir =
  Filename.concat (Filename.concat masc_dir "patchbay") "walk-receipts"

let path_of_digest ~masc_dir digest =
  Filename.concat (receipts_dir ~masc_dir) (Agent_core_sha256.to_hex digest ^ ".json")

(* Writing *)

let claim_to_yojson c =
  `Assoc
    [ ("policy", K.policy_to_yojson c.policy)
    ; ( "input"
      , `Assoc
          [ ("subject_key", `String c.input.subject_key)
          ; ("text", `String c.input.text)
          ] )
    ; ("claimed_at", `Float c.claimed_at)
    ]

let answered_to_yojson kind (r : A.answer_ref) =
  `Assoc
    [ ("kind", `String kind); ("digest", `String (Agent_core_sha256.to_hex r.digest)) ]

let result_to_yojson = function
  | Answered r -> answered_to_yojson "answered" r
  | Answered_reviewed r -> answered_to_yojson "answered_reviewed" r
  | Blocked reason ->
    `Assoc
      [ ("kind", `String "blocked")
      ; ("reason", `String (N.block_reason_name reason))
      ]
  | Failed failure ->
    `Assoc
      [ ("kind", `String "failed")
      ; ("failure", `String (N.failure_name failure))
      ]

let recipient_to_yojson r =
  `Assoc
    [ ("recipient", `String r.recipient)
    ; ("status", `String (N.recipient_status_name r.status))
    ]

let settled_fields s recipients =
  [ ("result", result_to_yojson s.result)
  ; ("wiring_rev", `String s.wiring_rev)
  ; ("settled_at", `Float s.settled_at)
  ; ("recipients", `List (List.map recipient_to_yojson recipients))
  ]

let stage_to_yojson = function
  | Claimed { incarnation } ->
    `Assoc
      [ ("state", `String "claimed"); ("incarnation", `String (I.to_string incarnation)) ]
  | Settled { settlement; recipients } ->
    `Assoc (("state", `String "settled") :: settled_fields settlement recipients)
  | Emitted { settlement; recipients; emitted_at } ->
    `Assoc
      ((("state", `String "emitted") :: settled_fields settlement recipients)
       @ [ ("emitted_at", `Float emitted_at) ])

let to_yojson r =
  `Assoc
    ((("schema_version", `Int schema_version)
      :: ("receipt_id", `String (K.receipt_id r.key))
      :: K.to_fields r.key)
     @ [ ("claim", claim_to_yojson r.claim); ("stage", stage_to_yojson r.stage) ])

(* Reading *)

let input_of_yojson json =
  let context = "input" in
  let* fields = J.fields ~context ~allowed:[ "subject_key"; "text" ] json in
  let* subject_key = J.req_non_blank ~context fields "subject_key" in
  let* text = J.req_non_blank ~context fields "text" in
  Ok { subject_key; text }

let claim_of_yojson json =
  let context = "claim" in
  let* fields =
    J.fields ~context ~allowed:[ "policy"; "input"; "claimed_at" ] json
  in
  let* policy_json = J.field ~context fields "policy" in
  let* policy = K.policy_of_yojson policy_json in
  let* input_json = J.field ~context fields "input" in
  let* input = input_of_yojson input_json in
  let* claimed_at = J.req_time ~context fields "claimed_at" in
  Ok { policy; input; claimed_at }

let result_of_yojson ~key json =
  let context = "result" in
  let* fields =
    J.fields ~context ~allowed:[ "kind"; "digest"; "reason"; "failure" ] json
  in
  let only names = J.fields ~context ~allowed:("kind" :: names) json in
  let answer_ref () =
    let* _ = only [ "digest" ] in
    let* text = J.req_string ~context fields "digest" in
    match Agent_core_sha256.of_hex text with
    | Ok digest -> Ok { A.key; digest }
    | Error (_ : Agent_core_sha256.hex_error) ->
      Error (Printf.sprintf "answer digest %S is not 64 lowercase hex" text)
  in
  let* kind = J.req_string ~context fields "kind" in
  match kind with
  | "answered" ->
    let* r = answer_ref () in
    Ok (Answered r)
  | "answered_reviewed" ->
    let* r = answer_ref () in
    Ok (Answered_reviewed r)
  | "blocked" ->
    let* _ = only [ "reason" ] in
    let* name = J.req_string ~context fields "reason" in
    let* reason = J.named ~context ~what:"block reason" N.block_reason_of_name name in
    Ok (Blocked reason)
  | "failed" ->
    let* _ = only [ "failure" ] in
    let* name = J.req_string ~context fields "failure" in
    let* failure = J.named ~context ~what:"walk failure" N.failure_of_name name in
    Ok (Failed failure)
  | other -> Error (Printf.sprintf "%s: unknown kind %S" context other)

let recipient_of_yojson json =
  let context = "recipient" in
  let* fields = J.fields ~context ~allowed:[ "recipient"; "status" ] json in
  let* recipient = J.req_non_blank ~context fields "recipient" in
  let* name = J.req_string ~context fields "status" in
  let* status =
    J.named ~context ~what:"recipient status" N.recipient_status_of_name name
  in
  Ok { recipient; status }

let rec check_unique seen = function
  | [] -> Ok ()
  | r :: rest ->
    if List.mem r.recipient seen
    then Error (Printf.sprintf "recipients: %S is listed twice" r.recipient)
    else check_unique (r.recipient :: seen) rest

let settled_of_fields ~key ~context fields =
  let* result_json = J.field ~context fields "result" in
  let* result = result_of_yojson ~key result_json in
  let* wiring_rev = J.req_non_blank ~context fields "wiring_rev" in
  let* settled_at = J.req_time ~context fields "settled_at" in
  let* items = J.req_list ~context fields "recipients" in
  let* recipients = J.map_result recipient_of_yojson items in
  let* () = check_unique [] recipients in
  Ok ({ result; wiring_rev; settled_at }, recipients)

let settled_keys = [ "state"; "result"; "wiring_rev"; "settled_at"; "recipients" ]

let stage_of_yojson ~key json =
  let context = "stage" in
  let* fields =
    J.fields ~context ~allowed:("incarnation" :: "emitted_at" :: settled_keys) json
  in
  let* state = J.req_string ~context fields "state" in
  match state with
  | "claimed" ->
    let* _ = J.fields ~context ~allowed:[ "state"; "incarnation" ] json in
    let* name = J.req_string ~context fields "incarnation" in
    let* incarnation = I.of_string name in
    Ok (Claimed { incarnation })
  | "settled" ->
    let* _ = J.fields ~context ~allowed:settled_keys json in
    let* settlement, recipients = settled_of_fields ~key ~context fields in
    Ok (Settled { settlement; recipients })
  | "emitted" ->
    let* _ = J.fields ~context ~allowed:("emitted_at" :: settled_keys) json in
    let* settlement, recipients = settled_of_fields ~key ~context fields in
    let* emitted_at = J.req_time ~context fields "emitted_at" in
    (* Emitted is written only once no recipient is pending. *)
    if L.all_settled (statuses recipients)
    then Ok (Emitted { settlement; recipients; emitted_at })
    else Error (Printf.sprintf "%s: emitted with a pending recipient" context)
  | other -> Error (Printf.sprintf "%s: unknown state %S" context other)

let of_yojson json =
  let context = "walk_receipt" in
  let* fields =
    J.fields ~context
      ~allowed:
        [ "schema_version"; "receipt_id"; "patch_id"; "walk_id"; "event_id"
        ; "claim"; "stage" ]
      json
  in
  let* () = J.check_schema ~context ~expected:schema_version fields in
  let* key = K.of_fields ~context fields in
  let* receipt_id = J.req_string ~context fields "receipt_id" in
  let* () =
    if String.equal receipt_id (K.receipt_id key)
    then Ok ()
    else
      Error
        (Printf.sprintf "%s: receipt_id %S is not the one its key derives"
           context receipt_id)
  in
  let* claim_json = J.field ~context fields "claim" in
  let* claim = claim_of_yojson claim_json in
  let* stage_json = J.field ~context fields "stage" in
  let* stage = stage_of_yojson ~key stage_json in
  Ok { key; claim; stage }
