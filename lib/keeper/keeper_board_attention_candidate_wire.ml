module Board_signal = Keeper_world_observation_board_signal
module Candidate_map = Map.Make (String)
module Partition_generation = Keeper_board_attention_partition_generation

type delivery_failure_kind =
  | Durable_delivery_unavailable

type delivery_failure =
  { kind : delivery_failure_kind
  ; detail : string
  ; failed_at : float
  }

type system_one_provenance =
  { destination_uri : string
  ; answering_model_id : string
  ; request_body_sha256 : string
  }

type judgment_source =
  | Exact_attempt of
      { call_id : string
      ; plan_fingerprint : string
      ; request_body_sha256 : string
      }
  | Cli_lane_slot
  | Vendor_system_one of system_one_provenance

type judgment =
  { verdict : Keeper_board_attention_judgment.t
  ; slot_id : string
  ; source : judgment_source
  ; judged_at : float
  }

type delivery =
  | Enqueued_to_keeper_lane
  | Not_relevant
[@@deriving enumerate]

(* A candidate persists the current typed Board signal only. Historical post/comment
   snapshots are neither identity nor judgment input, so retaining them would
   make stale context look authoritative. *)
type pending_state = { last_delivery_failure : delivery_failure option }

type judged_state =
  { judgment : judgment
  ; last_delivery_failure : delivery_failure option
  }

type author = Board_signal.author =
  | Keeper_author
  | Human_author

type exact_provenance =
  { slot_id : string
  ; call_id : string
  ; plan_fingerprint : string
  ; request_body_sha256 : string
  }

type visit =
  | Http_visit of exact_provenance
  | Cli_visit of
      { runtime_id : string
      ; call_id : string
      ; prompt_sha256 : string
      }

type judgment_failure =
  { last_visit : visit option
  ; partition_id : string
  ; partition_generation : Partition_generation.t
  ; failed_at : float
  }

type failed_state =
  { failure : judgment_failure
  ; last_delivery_failure : delivery_failure option
  }

type failure_delivery =
  | Failure_enqueued_to_keeper_lane
  | Parent_not_discoverable
  | Keeper_authored_not_forwarded
[@@deriving enumerate]

type consumed_resolution =
  | Judged_and_delivered of
      { judgment : judgment
      ; delivery : delivery
      }
  | Failed_and_delivered of
      { failure : judgment_failure
      ; delivery : failure_delivery
      }

type consumed_state =
  { resolution : consumed_resolution
  ; consumed_at : float
  }

type status =
  | Pending of pending_state
  | Judged of judged_state
  | Judgment_failed of failed_state
  | Consumed of consumed_state

type candidate =
  { candidate_id : string
  ; keeper_name : string
  ; signal : Board_dispatch.board_signal
  ; audience : Board.audience
  ; author : author
  ; keeper_context : Yojson.Safe.t
        (* 후보가 속한 파티션의 정체성이다 ([Context_key]). 소비된 뒤에도
           소속을 확인하므로 상태와 함께 사라지지 않는다. *)
  ; recorded_at : float
  ; status : status
  }

(* v9 is a hard cut: every row names who wrote its Board event ([author]),
   and a walk that ends on a failure that can be about the input leaves its
   candidate [Judgment_failed] with the last visit the walk bound. A
   consumed row says whether it consumed a judgment or a judgment failure
   ([resolution]). The deployment preflight rejects a ledger that holds any
   non-v9 row, so older rows are never decoded as v9. *)
let schema_version = 9

let author_to_string = function
  | Keeper_author -> "keeper"
  | Human_author -> "human"
;;

let author_of_string = function
  | "keeper" -> Some Keeper_author
  | "human" -> Some Human_author
  | _ -> None
;;

let delivery_failure_kind_to_string = function
  | Durable_delivery_unavailable -> "durable_delivery_unavailable"
;;

let delivery_failure_kind_of_string = function
  | "durable_delivery_unavailable" -> Some Durable_delivery_unavailable
  | _ -> None
;;

let delivery_to_string = function
  | Enqueued_to_keeper_lane -> "enqueued_to_keeper_lane"
  | Not_relevant -> "not_relevant"
;;

let delivery_of_string s = List.find_opt (fun v -> String.equal (delivery_to_string v) s) all_of_delivery
;;

let failure_delivery_to_string = function
  | Failure_enqueued_to_keeper_lane -> "failure_enqueued_to_keeper_lane"
  | Parent_not_discoverable -> "parent_not_discoverable"
  | Keeper_authored_not_forwarded -> "keeper_authored_not_forwarded"
;;

let failure_delivery_of_string s =
  List.find_opt
    (fun v -> String.equal (failure_delivery_to_string v) s)
    all_of_failure_delivery
;;

let queue_reaction_to_yojson (reaction : Board_dispatch.board_reaction_change) =
  `Assoc
    [ ( "target_type"
      , `String (Board.reaction_target_type_to_string reaction.target_type) )
    ; "target_id", `String reaction.target_id
    ; "user_id", `String reaction.user_id
    ; "emoji", `String reaction.emoji
    ; "reacted", `Bool reaction.reacted
    ]
;;

let queue_vote_to_yojson (vote : Board_dispatch.board_vote_change) =
  let target_kind, target_id =
    match vote.target with
    | Board_dispatch.Vote_on_post post_id -> "post", post_id
    | Board_dispatch.Vote_on_comment comment_id -> "comment", comment_id
  in
  `Assoc
    [ "target_kind", `String target_kind
    ; "target_id", `String target_id
    ; "target_author", `String vote.target_author
    ; "voter", `String vote.voter
    ; "direction", `String (Board.vote_direction_to_string vote.direction)
    ]
;;

let signal_kind_to_string = function
  | Board_dispatch.Board_post_created -> "post_created"
  | Board_dispatch.Board_post_updated _ -> "post_updated"
  | Board_dispatch.Board_comment_added _ -> "comment_added"
  | Board_dispatch.Board_reaction_changed _ -> "reaction_changed"
  | Board_dispatch.Board_vote_cast _ -> "vote_cast"
;;

let render_signal ~relation (signal : Board_dispatch.board_signal) =
  let comment_id, parent_id =
    match signal.kind with
    | Board_dispatch.Board_comment_added identity ->
      ( Some (Board.Comment_id.to_string identity.comment_id)
      , Option.map Board.Comment_id.to_string identity.parent_id )
    | Board_dispatch.Board_post_created
    | Board_dispatch.Board_post_updated _
    | Board_dispatch.Board_reaction_changed _
    | Board_dispatch.Board_vote_cast _ -> None, None
  in
  `Assoc
    (relation @
     [ "kind", `String (signal_kind_to_string signal.kind)
     ; "post_id", `String signal.post_id
     ; "comment_id", Json_encode.option (fun value -> `String value) comment_id
     ; "parent_id", Json_encode.option (fun value -> `String value) parent_id
     ; "author", `String signal.author
     ; "title", `String signal.title
     ; "content", `String signal.content
     ; "hearth", Json_encode.option (fun value -> `String value) signal.hearth
     ; "updated_at", Json_encode.option (fun value -> `Float value) signal.updated_at
     ; ( "reaction"
       , match signal.kind with
         | Board_dispatch.Board_reaction_changed reaction ->
           queue_reaction_to_yojson reaction
         | Board_dispatch.Board_post_created
         | Board_dispatch.Board_post_updated _
         | Board_dispatch.Board_comment_added _
         | Board_dispatch.Board_vote_cast _ -> `Null )
     ]
     @
     match signal.kind with
     | Board_dispatch.Board_post_updated { content_updated_at } ->
       [ "content_updated_at", `Float content_updated_at ]
     | Board_dispatch.Board_vote_cast vote -> [ "vote", queue_vote_to_yojson vote ]
     | Board_dispatch.Board_post_created
     | Board_dispatch.Board_comment_added _
     | Board_dispatch.Board_reaction_changed _ -> [])
;;

let signal_to_yojson signal = render_signal ~relation:[] signal

(* On the thread route, wake_reason sends a reply to the post and parent
   authors directly. Only an Unaddressed_comment can reach this judgment.
   A parent id alone says nothing about other routes. Keep this observation
   out of the stored signal and derive it from the admitted candidate. *)
let judgment_signal (candidate : candidate) =
  let relation =
    match candidate.signal.kind with
    | Board_dispatch.Board_comment_added { parent_id = Some _; _ } ->
      (match candidate.audience with
       | Board.Thread_participants -> [ "reply_to_other_author", `Bool true ]
       | Board.Targets _ | Board.Broadcast | Board.Discoverable -> [])
    | Board_dispatch.Board_comment_added { parent_id = None; _ }
    | Board_dispatch.Board_post_created
    | Board_dispatch.Board_post_updated _
    | Board_dispatch.Board_reaction_changed _
    | Board_dispatch.Board_vote_cast _ -> []
  in
  render_signal ~relation candidate.signal
;;

let keeper_context_to_yojson (meta : Keeper_meta_contract.keeper_meta) =
  `Assoc
    [ "lane_keeper_name", `String meta.name
    ; ( "board_interests"
      , Json_encode.string_list
          (Keeper_types_profile_toml.normalize_board_interests meta.board_interests) )
    ]
;;

let candidate_id_of_signal ~keeper_name (signal : Board_dispatch.board_signal) =
  let identity =
    match signal.kind with
    | Board_dispatch.Board_post_created ->
      (* Identity is the typed event key only. The world-observation backlog
         scanner re-synthesizes [Board_post_created] with the post's *current*
         [updated_at] on every cycle, so any volatile field (updated_at,
         content) in this hash defeats [Candidate_already_present] idempotence:
         one post minted 68 candidates = 68 model judgments (#28607). *)
      `Assoc
        [ "keeper_name", `String keeper_name
        ; "kind", `String (signal_kind_to_string signal.kind)
        ; "post_id", `String signal.post_id
        ]
    | Board_dispatch.Board_post_updated { content_updated_at } ->
      `Assoc
        [ "keeper_name", `String keeper_name
        ; "kind", `String "post_updated"
        ; "post_id", `String signal.post_id
        ; "content_updated_at", `Float content_updated_at
        ]
    | Board_dispatch.Board_comment_added identity ->
      `Assoc
        [ "keeper_name", `String keeper_name
        ; "kind", `String (signal_kind_to_string signal.kind)
        ; "post_id", `String signal.post_id
        ; "comment_id", `String (Board.Comment_id.to_string identity.comment_id)
        ]
    | Board_dispatch.Board_reaction_changed _
    | Board_dispatch.Board_vote_cast _ ->
      `Assoc
        [ "keeper_name", `String keeper_name
        ; "signal", signal_to_yojson signal
        ]
  in
  Agent_core_sha256.hex (Yojson.Safe.to_string identity)
;;

(* Must stay in lockstep with [candidate_id_of_signal]: two signals are
   identity-equal exactly when that function hashes them identically for the
   same keeper. [record] uses this to converge a re-scanned signal whose
   volatile fields (updated_at, content) drifted onto the persisted candidate. *)
let signal_identity_equal
      (left : Board_dispatch.board_signal)
      (right : Board_dispatch.board_signal)
  =
  match left.kind, right.kind with
  | Board_dispatch.Board_post_created, Board_dispatch.Board_post_created ->
    String.equal left.post_id right.post_id
  | Board_dispatch.Board_post_updated left_edit, Board_dispatch.Board_post_updated right_edit ->
    String.equal left.post_id right.post_id
    && Float.equal left_edit.content_updated_at right_edit.content_updated_at
  | ( Board_dispatch.Board_comment_added left_identity
    , Board_dispatch.Board_comment_added right_identity ) ->
    String.equal left.post_id right.post_id
    && String.equal
         (Board.Comment_id.to_string left_identity.comment_id)
         (Board.Comment_id.to_string right_identity.comment_id)
  | Board_dispatch.Board_reaction_changed _, Board_dispatch.Board_reaction_changed _ ->
    left = right
  | Board_dispatch.Board_vote_cast _, Board_dispatch.Board_vote_cast _ -> left = right
  | Board_dispatch.Board_post_created,
    ( Board_dispatch.Board_post_updated _ | Board_dispatch.Board_comment_added _
    | Board_dispatch.Board_reaction_changed _ | Board_dispatch.Board_vote_cast _ )
  | Board_dispatch.Board_post_updated _,
    ( Board_dispatch.Board_post_created | Board_dispatch.Board_comment_added _
    | Board_dispatch.Board_reaction_changed _ | Board_dispatch.Board_vote_cast _ )
  | Board_dispatch.Board_comment_added _,
    ( Board_dispatch.Board_post_created | Board_dispatch.Board_post_updated _
    | Board_dispatch.Board_reaction_changed _ | Board_dispatch.Board_vote_cast _ )
  | Board_dispatch.Board_reaction_changed _,
    ( Board_dispatch.Board_post_created | Board_dispatch.Board_post_updated _
    | Board_dispatch.Board_comment_added _ | Board_dispatch.Board_vote_cast _ )
  | Board_dispatch.Board_vote_cast _,
    ( Board_dispatch.Board_post_created | Board_dispatch.Board_post_updated _
    | Board_dispatch.Board_comment_added _ | Board_dispatch.Board_reaction_changed _ ) -> false
;;

let of_board_signal
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~author
      ~recorded_at
      (addressed : Board_dispatch.addressed_board_signal)
  =
  let keeper_context = keeper_context_to_yojson meta in
  let candidate_id = candidate_id_of_signal ~keeper_name:meta.name addressed.signal in
  { candidate_id
  ; keeper_name = meta.name
  ; signal = addressed.signal
  ; audience = addressed.audience
  ; author
  ; keeper_context
  ; recorded_at
  ; status = Pending { last_delivery_failure = None }
  }
;;

let delivery_failure_to_yojson failure =
  `Assoc
    [ "kind", `String (delivery_failure_kind_to_string failure.kind)
    ; "detail", `String failure.detail
    ; "failed_at", `Float failure.failed_at
    ]
;;

let system_one_provenance_fields ~model provenance =
  [ "endpoint", `String provenance.destination_uri
  ; "model", model
  ; "request_body_sha256", `String provenance.request_body_sha256
  ]
;;

(* A direct decision server can put arbitrary text in its model field.
   Only repeat a name known from the request in operational logs. *)
let system_one_provenance_to_yojson ~requested_model provenance =
  let model =
    if String.equal requested_model provenance.answering_model_id
    then `String requested_model
    else `Null
  in
  `Assoc (system_one_provenance_fields ~model provenance)
;;

let judgment_source_to_yojson = function
  | Exact_attempt { call_id; plan_fingerprint; request_body_sha256 } ->
    `Assoc
      [ "kind", `String "exact_attempt"
      ; "call_id", `String call_id
      ; "plan_fingerprint", `String plan_fingerprint
      ; "request_body_sha256", `String request_body_sha256
      ]
  | Cli_lane_slot -> `Assoc [ "kind", `String "cli_lane_slot" ]
  | Vendor_system_one provenance ->
    `Assoc
      (("kind", `String "vendor_system_one")
       :: system_one_provenance_fields ~model:(`String provenance.answering_model_id) provenance)
;;

let judgment_to_yojson judgment =
  `Assoc
    [ "verdict", Keeper_board_attention_judgment.to_yojson judgment.verdict
    ; "slot_id", `String judgment.slot_id
    ; "source", judgment_source_to_yojson judgment.source
    ; "judged_at", `Float judgment.judged_at
    ]
;;

let visit_to_yojson = function
  | Http_visit (provenance : exact_provenance) ->
    `Assoc
      [ "kind", `String "http"
      ; "slot_id", `String provenance.slot_id
      ; "call_id", `String provenance.call_id
      ; "plan_fingerprint", `String provenance.plan_fingerprint
      ; "request_body_sha256", `String provenance.request_body_sha256
      ]
  | Cli_visit { runtime_id; call_id; prompt_sha256 } ->
    `Assoc
      [ "kind", `String "cli"
      ; "runtime_id", `String runtime_id
      ; "call_id", `String call_id
      ; "prompt_sha256", `String prompt_sha256
      ]
;;

let judgment_failure_fields (failure : judgment_failure) =
  [ "last_visit", Json_encode.option visit_to_yojson failure.last_visit
  ; "partition_id", `String failure.partition_id
  ; "partition_generation", Partition_generation.to_yojson failure.partition_generation
  ; "failed_at", `Float failure.failed_at
  ]
;;

let resolution_to_yojson = function
  | Judged_and_delivered { judgment; delivery } ->
    `Assoc
      [ "kind", `String "judged"
      ; "judgment", judgment_to_yojson judgment
      ; "delivery", `String (delivery_to_string delivery)
      ]
  | Failed_and_delivered { failure; delivery } ->
    `Assoc
      ((("kind", `String "failed") :: judgment_failure_fields failure)
       @ [ "delivery", `String (failure_delivery_to_string delivery) ])
;;

let status_to_yojson = function
  | Pending pending ->
    `Assoc
      [ "kind", `String "pending"
      ; ( "last_delivery_failure"
        , Json_encode.option
            delivery_failure_to_yojson
            pending.last_delivery_failure )
      ]
  | Judged judged ->
    `Assoc
      [ "kind", `String "judged"
      ; "judgment", judgment_to_yojson judged.judgment
      ; ( "last_delivery_failure"
        , Json_encode.option
            delivery_failure_to_yojson
            judged.last_delivery_failure )
      ]
  | Judgment_failed failed ->
    `Assoc
      ((("kind", `String "judgment_failed") :: judgment_failure_fields failed.failure)
       @ [ ( "last_delivery_failure"
           , Json_encode.option
               delivery_failure_to_yojson
               failed.last_delivery_failure )
         ])
  | Consumed consumed ->
    `Assoc
      [ "kind", `String "consumed"
      ; "resolution", resolution_to_yojson consumed.resolution
      ; "consumed_at", `Float consumed.consumed_at
      ]
;;

let candidate_to_json candidate =
  `Assoc
    [ "schema_version", `Int schema_version
    ; "candidate_id", `String candidate.candidate_id
    ; "keeper_name", `String candidate.keeper_name
    ; "signal", signal_to_yojson candidate.signal
    ; "audience", Board.to_yojson candidate.audience
    ; "author", `String (author_to_string candidate.author)
    ; "keeper_context", candidate.keeper_context
    ; "recorded_at", `Float candidate.recorded_at
    ; "status", status_to_yojson candidate.status
    ]
;;

open Result.Syntax

module Context_key = struct
  type t = Yojson.Safe.t

  let rec canonicalize ~context = function
    | `Assoc fields ->
      let* canonical_fields =
        List.fold_left
          (fun result (key, value) ->
             let* fields = result in
             let* value = canonicalize ~context:(context ^ "." ^ key) value in
             Ok ((key, value) :: fields))
          (Ok [])
          fields
        |> Result.map List.rev
      in
      let sorted =
        List.sort
          (fun (left, _) (right, _) -> String.compare left right)
          canonical_fields
      in
      let rec reject_duplicate_keys previous = function
        | [] -> Ok ()
        | (key, _) :: rest ->
          (match previous with
           | Some prior when String.equal prior key ->
             Error (Printf.sprintf "%s contains duplicate object key %S" context key)
           | Some _ | None -> reject_duplicate_keys (Some key) rest)
      in
      let* () = reject_duplicate_keys None sorted in
      Ok (`Assoc sorted)
    | `List values ->
      List.fold_left
        (fun result value ->
           let* values = result in
           let* value = canonicalize ~context value in
           Ok (value :: values))
        (Ok [])
        values
      |> Result.map (fun values -> `List (List.rev values))
    | `Float value when not (Float.is_finite value) ->
      Error (context ^ " contains a non-finite number")
    | `Float value ->
      Ok (`Float (if Float.equal value 0.0 then 0.0 else value))
    | (`Bool _ | `Int _ | `Intlit _ | `Null | `String _) as scalar -> Ok scalar
  ;;

  let of_yojson = function
    | `Assoc _ as context -> canonicalize ~context:"keeper_context" context
    | _ -> Error "keeper_context must be an object"
  ;;

  (* 후보가 keeper_context 를 필드로 들고 있으므로 JSON 에서 파내지 않는다. *)
  let of_candidate candidate = of_yojson candidate.keeper_context

  let to_yojson context = context
  let to_canonical_string context = Yojson.Safe.to_string context
  let equal = ( = )
end

let assoc ~context = function
  | `Assoc fields -> Ok fields
  | _ -> Error (context ^ " must be an object")
;;

let field ~context key fields =
  match List.assoc_opt key fields with
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "%s missing field %s" context key)
;;

let string_json ~context = function
  | `String value -> Ok value
  | _ -> Error (context ^ " must be a string")
;;

let bool_json ~context = function
  | `Bool value -> Ok value
  | _ -> Error (context ^ " must be a boolean")
;;

let float_json ~context = function
  | `Float value -> Ok value
  | `Int value -> Ok (float_of_int value)
  | _ -> Error (context ^ " must be a number")
;;

let finite_time ~context value =
  if Float.is_finite value then Ok () else Error (context ^ " must be finite")
;;

let finite_float_json ~context json =
  let* value = float_json ~context json in
  let* () = finite_time ~context value in
  Ok value
;;

let nonblank_string ~context value =
  if String.equal (String.trim value) ""
  then Error (context ^ " must not be empty")
  else Ok ()
;;

let rec validate_finite_json ~context = function
  | `Float value -> finite_time ~context value
  | `Assoc fields ->
    List.fold_left
      (fun result (key, value) ->
         let* () = result in
         validate_finite_json ~context:(context ^ "." ^ key) value)
      (Ok ())
      fields
  | `List values ->
    let rec loop index = function
      | [] -> Ok ()
      | value :: rest ->
        let* () =
          validate_finite_json
            ~context:(Printf.sprintf "%s[%d]" context index)
            value
        in
        loop (index + 1) rest
    in
    loop 0 values
  | `Bool _ | `Int _ | `Intlit _ | `Null | `String _ -> Ok ()
;;

let validate_judgment ~context (judgment : judgment) =
  let* () =
    nonblank_string
      ~context:(context ^ ".verdict.rationale")
      judgment.verdict.rationale
  in
  let* () = nonblank_string ~context:(context ^ ".slot_id") judgment.slot_id in
  (* Only the exact arm has a receipt, and its three fields are the identity a
     completion is matched against, so each must be present. The CLI arm has
     nothing further to check: inventing a receipt for it would put an attempt
     that never happened into the durable record. The vendor arm names the
     request and response, so all three coordinates must be present. *)
  let* () =
    match judgment.source with
    | Cli_lane_slot -> Ok ()
    | Vendor_system_one provenance ->
      let context = context ^ ".source" in
      let* () =
        nonblank_string
          ~context:(context ^ ".endpoint")
          provenance.destination_uri
      in
      let* () =
        nonblank_string
          ~context:(context ^ ".model")
          provenance.answering_model_id
      in
      let* () =
        nonblank_string
          ~context:(context ^ ".request_body_sha256")
          provenance.request_body_sha256
      in
      if String.equal judgment.slot_id provenance.answering_model_id
      then Ok ()
      else Error (context ^ ".model must equal judgment slot_id")
    | Exact_attempt { call_id; plan_fingerprint; request_body_sha256 } ->
      let context = context ^ ".source" in
      let* () = nonblank_string ~context:(context ^ ".call_id") call_id in
      let* () =
        nonblank_string ~context:(context ^ ".plan_fingerprint") plan_fingerprint
      in
      nonblank_string
        ~context:(context ^ ".request_body_sha256")
        request_body_sha256
  in
  finite_time ~context:(context ^ ".judged_at") judgment.judged_at
;;

let validate_optional_delivery_failure = function
  | None -> Ok ()
  | Some (failure : delivery_failure) ->
    finite_time
      ~context:"candidate.status.last_delivery_failure.failed_at"
      failure.failed_at
;;

let validate_visit ~context = function
  | Http_visit (provenance : exact_provenance) ->
    let* () = nonblank_string ~context:(context ^ ".slot_id") provenance.slot_id in
    let* () = nonblank_string ~context:(context ^ ".call_id") provenance.call_id in
    let* () =
      nonblank_string
        ~context:(context ^ ".plan_fingerprint")
        provenance.plan_fingerprint
    in
    nonblank_string
      ~context:(context ^ ".request_body_sha256")
      provenance.request_body_sha256
  | Cli_visit { runtime_id; call_id; prompt_sha256 } ->
    let* () = nonblank_string ~context:(context ^ ".runtime_id") runtime_id in
    let* () = nonblank_string ~context:(context ^ ".call_id") call_id in
    nonblank_string ~context:(context ^ ".prompt_sha256") prompt_sha256
;;

let validate_judgment_failure (failure : judgment_failure) =
  let* () =
    match failure.last_visit with
    | Some visit -> validate_visit ~context:"candidate.status.last_visit" visit
    | None -> Ok ()
  in
  let* () =
    nonblank_string ~context:"candidate.status.partition_id" failure.partition_id
  in
  finite_time ~context:"candidate.status.failed_at" failure.failed_at
;;

let validate_candidate_state (candidate : candidate) =
  let* () = finite_time ~context:"candidate.recorded_at" candidate.recorded_at in
  match candidate.status with
  | Pending pending -> validate_optional_delivery_failure pending.last_delivery_failure
  | Judged judged ->
    let* () =
      validate_judgment ~context:"candidate.status.judgment" judged.judgment
    in
    validate_optional_delivery_failure judged.last_delivery_failure
  | Judgment_failed failed ->
    let* () = validate_judgment_failure failed.failure in
    validate_optional_delivery_failure failed.last_delivery_failure
  | Consumed consumed ->
    let* () =
      match consumed.resolution with
      | Judged_and_delivered { judgment; delivery = (_ : delivery) } ->
        validate_judgment ~context:"candidate.status.judgment" judgment
      | Failed_and_delivered { failure; delivery = (_ : failure_delivery) } ->
        validate_judgment_failure failure
    in
    finite_time ~context:"candidate.status.consumed_at" consumed.consumed_at
;;

let optional_json parser = function
  | `Null -> Ok None
  | value ->
    let* parsed = parser value in
    Ok (Some parsed)
;;

let parse_reaction json =
  let context = "candidate.signal.reaction" in
  let* fields = assoc ~context json in
  let* () =
    Json_decode_fields.object_members
      ~context
      ~required:[ "target_type"; "target_id"; "user_id"; "emoji"; "reacted" ]
      fields
  in
  let* target_type_json = field ~context "target_type" fields in
  let* target_type_raw = string_json ~context:(context ^ ".target_type") target_type_json in
  let* target_type =
    match Board.reaction_target_type_of_string_opt target_type_raw with
    | Some target_type -> Ok target_type
    | None -> Error (Printf.sprintf "unknown reaction target type %S" target_type_raw)
  in
  let* target_id_json = field ~context "target_id" fields in
  let* target_id = string_json ~context:(context ^ ".target_id") target_id_json in
  let* user_id_json = field ~context "user_id" fields in
  let* user_id = string_json ~context:(context ^ ".user_id") user_id_json in
  let* emoji_json = field ~context "emoji" fields in
  let* emoji = string_json ~context:(context ^ ".emoji") emoji_json in
  let* reacted_json = field ~context "reacted" fields in
  let* reacted = bool_json ~context:(context ^ ".reacted") reacted_json in
  Ok
    { Board_dispatch.target_type = target_type
    ; target_id
    ; user_id
    ; emoji
    ; reacted
    }
;;

let parse_vote json =
  let context = "candidate.signal.vote" in
  let* fields = assoc ~context json in
  let* () =
    Json_decode_fields.object_members
      ~context
      ~required:[ "target_kind"; "target_id"; "target_author"; "voter"; "direction" ]
      fields
  in
  let* target_kind_json = field ~context "target_kind" fields in
  let* target_kind = string_json ~context:(context ^ ".target_kind") target_kind_json in
  let* target_id_json = field ~context "target_id" fields in
  let* target_id = string_json ~context:(context ^ ".target_id") target_id_json in
  let* target =
    match target_kind with
    | "post" -> Ok (Board_dispatch.Vote_on_post target_id)
    | "comment" -> Ok (Board_dispatch.Vote_on_comment target_id)
    | other -> Error (Printf.sprintf "unknown vote target kind %S" other)
  in
  let* target_author_json = field ~context "target_author" fields in
  let* target_author =
    string_json ~context:(context ^ ".target_author") target_author_json
  in
  let* voter_json = field ~context "voter" fields in
  let* voter = string_json ~context:(context ^ ".voter") voter_json in
  let* direction_json = field ~context "direction" fields in
  let* direction_raw = string_json ~context:(context ^ ".direction") direction_json in
  let* direction =
    match Board.vote_direction_of_string_opt direction_raw with
    | Some direction -> Ok direction
    | None -> Error (Printf.sprintf "unknown vote direction %S" direction_raw)
  in
  Ok { Board_dispatch.target = target; target_author; voter; direction }
;;

let signal_base_fields =
  [ "kind"
  ; "post_id"
  ; "comment_id"
  ; "parent_id"
  ; "author"
  ; "title"
  ; "content"
  ; "hearth"
  ; "updated_at"
  ; "reaction"
  ]
;;

let comment_id_of_string ~context raw =
  match Board.Comment_id.of_string raw with
  | Error _ -> Error (context ^ " must be a current Board comment id")
  | Ok comment_id ->
    if String.equal (Board.Comment_id.to_string comment_id) raw
    then Ok comment_id
    else Error (context ^ " must use the canonical Board comment id spelling")
;;

let signal_of_yojson json =
  let context = "candidate.signal" in
  let* fields = assoc ~context json in
  let* kind_json = field ~context "kind" fields in
  let* kind_raw = string_json ~context:(context ^ ".kind") kind_json in
  (* Kind-specific fields are required only for the variant that owns them. *)
  let* expected_fields =
    match kind_raw with
    | "vote_cast" -> Ok (signal_base_fields @ [ "vote" ])
    | "post_updated" -> Ok (signal_base_fields @ [ "content_updated_at" ])
    | "post_created" | "comment_added" | "reaction_changed" -> Ok signal_base_fields
    | value -> Error (Printf.sprintf "unknown Board signal kind %S" value)
  in
  let* () = Json_decode_fields.object_members ~context ~required:expected_fields fields in
  let* reaction_json = field ~context "reaction" fields in
  let* post_id_json = field ~context "post_id" fields in
  let* post_id = string_json ~context:(context ^ ".post_id") post_id_json in
  let* comment_id_json = field ~context "comment_id" fields in
  let* comment_id =
    optional_json (string_json ~context:(context ^ ".comment_id")) comment_id_json
  in
  let* parent_id_json = field ~context "parent_id" fields in
  let* parent_id =
    optional_json (string_json ~context:(context ^ ".parent_id")) parent_id_json
  in
  let no_comment_identity kind =
    match comment_id, parent_id with
    | None, None -> Ok kind
    | _ ->
      Error (context ^ ".comment_id and .parent_id are only valid for comment_added")
  in
  let* kind =
    match kind_raw, reaction_json with
    | "post_created", `Null -> no_comment_identity Board_dispatch.Board_post_created
    | "post_updated", `Null ->
      let* json = field ~context "content_updated_at" fields in
      let* content_updated_at = finite_float_json ~context:(context ^ ".content_updated_at") json in
      no_comment_identity (Board_dispatch.Board_post_updated { content_updated_at })
    | "comment_added", `Null ->
      (match comment_id with
       | None -> Error (context ^ ".comment_id is required for comment_added")
       | Some comment_id ->
         let* comment_id =
           comment_id_of_string ~context:(context ^ ".comment_id") comment_id
         in
         let* parent_id =
           match parent_id with
           | None -> Ok None
           | Some parent_id ->
             comment_id_of_string ~context:(context ^ ".parent_id") parent_id
             |> Result.map Option.some
         in
         Ok (Board_dispatch.Board_comment_added { comment_id; parent_id }))
    | "reaction_changed", (`Assoc _ as json) ->
      let* reaction = parse_reaction json in
      no_comment_identity (Board_dispatch.Board_reaction_changed reaction)
    | "vote_cast", `Null ->
      let* vote_json = field ~context "vote" fields in
      let* vote = parse_vote vote_json in
      no_comment_identity (Board_dispatch.Board_vote_cast vote)
    | "post_created", _ | "comment_added", _ | "vote_cast", _ ->
      Error "non-reaction Board signal must carry reaction=null"
    | "reaction_changed", _ -> Error "reaction_changed signal requires reaction object"
    | value, _ -> Error (Printf.sprintf "unknown Board signal kind %S" value)
  in
  let* author_json = field ~context "author" fields in
  let* author = string_json ~context:(context ^ ".author") author_json in
  let* title_json = field ~context "title" fields in
  let* title = string_json ~context:(context ^ ".title") title_json in
  let* content_json = field ~context "content" fields in
  let* content = string_json ~context:(context ^ ".content") content_json in
  let* hearth_json = field ~context "hearth" fields in
  let* hearth =
    optional_json (string_json ~context:(context ^ ".hearth")) hearth_json
  in
  let* updated_at_json = field ~context "updated_at" fields in
  let* updated_at =
    optional_json
      (finite_float_json ~context:(context ^ ".updated_at"))
      updated_at_json
  in
  let signal =
    { Board_dispatch.kind = kind
    ; post_id
    ; author
    ; title
    ; content
    ; hearth
    ; updated_at
    }
  in
  Ok signal
;;

let delivery_failure_of_yojson json =
  let context = "candidate.status.last_delivery_failure" in
  let* fields = assoc ~context json in
  let* () = Json_decode_fields.object_members ~context ~required:[ "kind"; "detail"; "failed_at" ] fields in
  let* kind_json = field ~context "kind" fields in
  let* kind_raw = string_json ~context:(context ^ ".kind") kind_json in
  let* kind =
    match delivery_failure_kind_of_string kind_raw with
    | Some kind -> Ok kind
    | None -> Error (Printf.sprintf "unknown delivery failure kind %S" kind_raw)
  in
  let* detail_json = field ~context "detail" fields in
  let* detail = string_json ~context:(context ^ ".detail") detail_json in
  let* failed_at_json = field ~context "failed_at" fields in
  let* failed_at =
    finite_float_json ~context:(context ^ ".failed_at") failed_at_json
  in
  Ok { kind; detail; failed_at }
;;

let judgment_source_of_yojson ~context json =
  let* fields = assoc ~context json in
  let* kind_json = field ~context "kind" fields in
  let* kind = string_json ~context:(context ^ ".kind") kind_json in
  match kind with
  | "exact_attempt" ->
    let* () =
      Json_decode_fields.object_members
        ~context
        ~required:[ "kind"; "call_id"; "plan_fingerprint"; "request_body_sha256" ]
        fields
    in
    let* call_id_json = field ~context "call_id" fields in
    let* call_id = string_json ~context:(context ^ ".call_id") call_id_json in
    let* plan_fingerprint_json = field ~context "plan_fingerprint" fields in
    let* plan_fingerprint =
      string_json ~context:(context ^ ".plan_fingerprint") plan_fingerprint_json
    in
    let* request_body_sha256_json = field ~context "request_body_sha256" fields in
    let* request_body_sha256 =
      string_json
        ~context:(context ^ ".request_body_sha256")
        request_body_sha256_json
    in
    Ok (Exact_attempt { call_id; plan_fingerprint; request_body_sha256 })
  | "cli_lane_slot" ->
    let* () = Json_decode_fields.object_members ~context ~required:[ "kind" ] fields in
    Ok Cli_lane_slot
  | "vendor_system_one" ->
    let* () =
      Json_decode_fields.object_members
        ~context
        ~required:[ "kind"; "endpoint"; "model"; "request_body_sha256" ]
        fields
    in
    let* destination_json = field ~context "endpoint" fields in
    let* destination_uri =
      string_json ~context:(context ^ ".endpoint") destination_json
    in
    let* model_json = field ~context "model" fields in
    let* answering_model_id =
      string_json ~context:(context ^ ".model") model_json
    in
    let* request_json = field ~context "request_body_sha256" fields in
    let* request_body_sha256 =
      string_json ~context:(context ^ ".request_body_sha256") request_json
    in
    Ok
      (Vendor_system_one
         { destination_uri; answering_model_id; request_body_sha256 })
  | other -> Error (context ^ ".kind is not a judgment source: " ^ other)
;;

let judgment_of_yojson json =
  let context = "candidate.status.judgment" in
  let* fields = assoc ~context json in
  let* () =
    Json_decode_fields.object_members ~context ~required:[ "verdict"; "slot_id"; "source"; "judged_at" ] fields
  in
  let* verdict_json = field ~context "verdict" fields in
  let* verdict = Keeper_board_attention_judgment.of_yojson verdict_json in
  let* slot_id_json = field ~context "slot_id" fields in
  let* slot_id = string_json ~context:(context ^ ".slot_id") slot_id_json in
  let* source_json = field ~context "source" fields in
  let* source =
    judgment_source_of_yojson ~context:(context ^ ".source") source_json
  in
  let* judged_at_json = field ~context "judged_at" fields in
  let* judged_at = float_json ~context:(context ^ ".judged_at") judged_at_json in
  let judgment = { verdict; slot_id; source; judged_at } in
  let* () = validate_judgment ~context judgment in
  Ok judgment
;;

(* Every string of a visit names a call masc bound, so an empty one is
   refused at decode as the partition ledger refuses it. *)
let nonempty_string_json ~context = function
  | `String value when not (String.equal value "") -> Ok value
  | `String _ -> Error (context ^ " must not be empty")
  | _ -> Error (context ^ " must be a string")
;;

let visit_of_yojson json =
  let context = "Board attention visit" in
  let* fields = assoc ~context json in
  let* kind_json = field ~context "kind" fields in
  let* kind = nonempty_string_json ~context:(context ^ ".kind") kind_json in
  match kind with
  | "http" ->
    let* () =
      Json_decode_fields.object_members
        ~context
        ~required:[ "kind"; "slot_id"; "call_id"; "plan_fingerprint"; "request_body_sha256" ]
        fields
    in
    let* slot_json = field ~context "slot_id" fields in
    let* slot_id = nonempty_string_json ~context:(context ^ ".slot_id") slot_json in
    let* call_json = field ~context "call_id" fields in
    let* call_id = nonempty_string_json ~context:(context ^ ".call_id") call_json in
    let* fingerprint_json = field ~context "plan_fingerprint" fields in
    let* plan_fingerprint =
      nonempty_string_json ~context:(context ^ ".plan_fingerprint") fingerprint_json
    in
    let* body_json = field ~context "request_body_sha256" fields in
    let* request_body_sha256 =
      nonempty_string_json ~context:(context ^ ".request_body_sha256") body_json
    in
    Ok (Http_visit { slot_id; call_id; plan_fingerprint; request_body_sha256 })
  | "cli" ->
    let* () =
      Json_decode_fields.object_members ~context ~required:[ "kind"; "runtime_id"; "call_id"; "prompt_sha256" ] fields
    in
    let* runtime_json = field ~context "runtime_id" fields in
    let* runtime_id = nonempty_string_json ~context:(context ^ ".runtime_id") runtime_json in
    let* call_json = field ~context "call_id" fields in
    let* call_id = nonempty_string_json ~context:(context ^ ".call_id") call_json in
    let* prompt_json = field ~context "prompt_sha256" fields in
    let* prompt_sha256 =
      nonempty_string_json ~context:(context ^ ".prompt_sha256") prompt_json
    in
    Ok (Cli_visit { runtime_id; call_id; prompt_sha256 })
  | value -> Error (Printf.sprintf "unknown Board attention visit kind %S" value)
;;

let judgment_failure_of_fields ~context fields =
  let* visit_json = field ~context "last_visit" fields in
  let* last_visit = optional_json visit_of_yojson visit_json in
  let* partition_json = field ~context "partition_id" fields in
  let* partition_id =
    string_json ~context:(context ^ ".partition_id") partition_json
  in
  let* generation_json = field ~context "partition_generation" fields in
  let* partition_generation = Partition_generation.of_yojson generation_json in
  let* failed_json = field ~context "failed_at" fields in
  let* failed_at =
    finite_float_json ~context:(context ^ ".failed_at") failed_json
  in
  Ok { last_visit; partition_id; partition_generation; failed_at }
;;

let judgment_failure_keys =
  [ "last_visit"; "partition_id"; "partition_generation"; "failed_at" ]
;;

let resolution_of_yojson json =
  let context = "candidate.status.resolution" in
  let* fields = assoc ~context json in
  let* kind_json = field ~context "kind" fields in
  let* kind = string_json ~context:(context ^ ".kind") kind_json in
  match kind with
  | "judged" ->
    let* () = Json_decode_fields.object_members ~context ~required:[ "kind"; "judgment"; "delivery" ] fields in
    let* judgment_json = field ~context "judgment" fields in
    let* judgment = judgment_of_yojson judgment_json in
    let* delivery_json = field ~context "delivery" fields in
    let* delivery_raw = string_json ~context:(context ^ ".delivery") delivery_json in
    (match delivery_of_string delivery_raw with
     | Some delivery -> Ok (Judged_and_delivered { judgment; delivery })
     | None -> Error (Printf.sprintf "unknown Board attention delivery %S" delivery_raw))
  | "failed" ->
    let* () =
      Json_decode_fields.object_members
        ~context
        ~required:(("kind" :: judgment_failure_keys) @ [ "delivery" ])
        fields
    in
    let* failure = judgment_failure_of_fields ~context fields in
    let* delivery_json = field ~context "delivery" fields in
    let* delivery_raw = string_json ~context:(context ^ ".delivery") delivery_json in
    (match failure_delivery_of_string delivery_raw with
     | Some delivery -> Ok (Failed_and_delivered { failure; delivery })
     | None ->
       Error
         (Printf.sprintf "unknown Board attention failure delivery %S" delivery_raw))
  | value -> Error (Printf.sprintf "unknown Board attention resolution %S" value)
;;

let status_of_yojson json =
  let context = "candidate.status" in
  let* fields = assoc ~context json in
  let* kind_json = field ~context "kind" fields in
  let* kind = string_json ~context:(context ^ ".kind") kind_json in
  match kind with
  | "pending" ->
    let* () = Json_decode_fields.object_members ~context ~required:[ "kind"; "last_delivery_failure" ] fields in
    let* failure_json = field ~context "last_delivery_failure" fields in
    let* last_delivery_failure =
      optional_json delivery_failure_of_yojson failure_json
    in
    Ok (Pending { last_delivery_failure })
  | "judged" ->
    let* () =
      Json_decode_fields.object_members
        ~context
        ~required:[ "kind"; "judgment"; "last_delivery_failure" ]
        fields
    in
    let* judgment_json = field ~context "judgment" fields in
    let* judgment = judgment_of_yojson judgment_json in
    let* failure_json = field ~context "last_delivery_failure" fields in
    let* last_delivery_failure =
      optional_json delivery_failure_of_yojson failure_json
    in
    Ok (Judged { judgment; last_delivery_failure })
  | "judgment_failed" ->
    let* () =
      Json_decode_fields.object_members
        ~context
        ~required:(("kind" :: judgment_failure_keys) @ [ "last_delivery_failure" ])
        fields
    in
    let* failure = judgment_failure_of_fields ~context fields in
    let* delivery_failure_json = field ~context "last_delivery_failure" fields in
    let* last_delivery_failure =
      optional_json delivery_failure_of_yojson delivery_failure_json
    in
    Ok (Judgment_failed { failure; last_delivery_failure })
  | "consumed" ->
    let* () = Json_decode_fields.object_members ~context ~required:[ "kind"; "resolution"; "consumed_at" ] fields in
    let* resolution_json = field ~context "resolution" fields in
    let* resolution = resolution_of_yojson resolution_json in
    let* consumed_at_json = field ~context "consumed_at" fields in
    let* consumed_at =
      finite_float_json ~context:(context ^ ".consumed_at") consumed_at_json
    in
    Ok (Consumed { resolution; consumed_at })
  | value -> Error (Printf.sprintf "unknown Board attention candidate status %S" value)
;;

let string_list_of_yojson ~context = function
  | `List values ->
    List.fold_left
      (fun result value ->
         let* decoded = result in
         let* value = string_json ~context value in
         Ok (value :: decoded))
      (Ok [])
      values
    |> Result.map List.rev
  | _ -> Error (context ^ " must be an array of strings")
;;

let keeper_context_current_fields = [ "lane_keeper_name"; "board_interests" ]
;;

let validate_keeper_context ~keeper_name json =
  let context = "candidate.keeper_context" in
  let* fields = assoc ~context json in
  let* () =
    Json_decode_fields.object_members
      ~context
      ~required:keeper_context_current_fields
      fields
  in
  let* lane_keeper_name_json = field ~context "lane_keeper_name" fields in
  let* lane_keeper_name =
    string_json
      ~context:(context ^ ".lane_keeper_name")
      lane_keeper_name_json
  in
  let* () =
    if String.equal lane_keeper_name keeper_name
    then Ok ()
    else Error (context ^ ".lane_keeper_name does not match candidate keeper_name")
  in
  let* interests_json = field ~context "board_interests" fields in
  let* interests =
    string_list_of_yojson
      ~context:(context ^ ".board_interests")
      interests_json
  in
  let* () =
    if interests = Keeper_types_profile_toml.normalize_board_interests interests
    then Ok ()
    else Error (context ^ ".board_interests must be normalized")
  in
  let* canonical = Context_key.of_yojson json in
  Ok (Context_key.to_yojson canonical)
;;

(* 요청은 후보의 현재 signal 과 Keeper 역할만 투영한다. candidate_id 와
   signal 이 후보에서 오므로 durable 정체성과 달라질 수 없다. 역할은
   partition identity와 같은 이름 및 정규화된 관심사만 보낸다. *)
let board_interests candidate =
  let context = "candidate.keeper_context" in
  let* canonical_context =
    validate_keeper_context
      ~keeper_name:candidate.keeper_name
      candidate.keeper_context
  in
  let* fields = assoc ~context canonical_context in
  let* interests_json = field ~context "board_interests" fields in
  string_list_of_yojson
    ~context:(context ^ ".board_interests")
    interests_json
;;

let keeper_role candidate =
  let* interests = board_interests candidate in
  Ok
    (`Assoc
       [ "name", `String candidate.keeper_name
       ; "board_interests", Json_encode.string_list interests
       ])
;;

let judgment_item candidate =
  `Assoc
    [ "candidate_id", `String candidate.candidate_id
    ; "signal", judgment_signal candidate
    ]
;;

let judgment_request candidate =
  let* role = keeper_role candidate in
  Ok
    (`Assoc
       [ "candidate_id", `String candidate.candidate_id
       ; "signal", judgment_signal candidate
       ; "keeper_role", role
       ])
;;

let singleton_judgment_request candidate =
  let* role = keeper_role candidate in
  Ok
    (`Assoc
       [ "keeper_role", role
       ; "items", `List [ judgment_item candidate ]
       ])
;;

let validate_candidate_keeper_context ~keeper_name keeper_context =
  let* canonical = validate_keeper_context ~keeper_name keeper_context in
  if Yojson.Safe.equal canonical keeper_context
  then Ok ()
  else
    Error "candidate.keeper_context does not match the current canonical schema"
;;

let validate_candidate_for_persistence candidate =
  let* () =
    validate_finite_json
      ~context:"candidate.signal"
      (signal_to_yojson candidate.signal)
  in
  let* () =
    validate_candidate_keeper_context
      ~keeper_name:candidate.keeper_name
      candidate.keeper_context
  in
  let expected_id =
    candidate_id_of_signal
      ~keeper_name:candidate.keeper_name
      candidate.signal
  in
  let* () =
    if String.equal candidate.candidate_id expected_id
    then Ok ()
    else Error "candidate_id does not match the exact Keeper and Board signal identity"
  in
  validate_candidate_state candidate
;;

let candidate_of_json json =
  let context = "board attention candidate" in
  let* fields = assoc ~context json in
  let* () =
    Json_decode_fields.object_members
      ~context
      ~required:[ "schema_version"
      ; "candidate_id"
      ; "keeper_name"
      ; "signal"
      ; "audience"
      ; "author"
      ; "keeper_context"
      ; "recorded_at"
      ; "status"
      ]
      fields
  in
  let* version_json = field ~context "schema_version" fields in
  let* () =
    match version_json with
    | `Int version when Int.equal version schema_version -> Ok ()
    | `Int version ->
      Error
        (Printf.sprintf
           "unsupported Board attention candidate schema version %d"
           version)
    | _ -> Error (context ^ ".schema_version must be an integer")
  in
  let* candidate_id_json = field ~context "candidate_id" fields in
  let* candidate_id = string_json ~context:(context ^ ".candidate_id") candidate_id_json in
  let* keeper_name_json = field ~context "keeper_name" fields in
  let* keeper_name = string_json ~context:(context ^ ".keeper_name") keeper_name_json in
  let* signal_json = field ~context "signal" fields in
  let* signal = signal_of_yojson signal_json in
  let* audience_json = field ~context "audience" fields in
  let* audience =
    match Board.of_yojson audience_json with
    | Some audience -> Ok audience
    | None -> Error (context ^ ".audience has unknown shape")
  in
  let* author_json = field ~context "author" fields in
  let* author_raw = string_json ~context:(context ^ ".author") author_json in
  let* author =
    match author_of_string author_raw with
    | Some author -> Ok author
    | None -> Error (Printf.sprintf "unknown Board attention candidate author %S" author_raw)
  in
  let expected_id = candidate_id_of_signal ~keeper_name signal in
  let* () =
    if String.equal candidate_id expected_id
    then Ok ()
    else Error "candidate_id does not match the exact Keeper and Board signal identity"
  in
  let* keeper_context = field ~context "keeper_context" fields in
  let* recorded_at_json = field ~context "recorded_at" fields in
  let* recorded_at =
    finite_float_json ~context:(context ^ ".recorded_at") recorded_at_json
  in
  let* status_json = field ~context "status" fields in
  let* status = status_of_yojson status_json in
  let candidate =
    { candidate_id
    ; keeper_name
    ; signal
    ; audience
    ; author
    ; keeper_context
    ; recorded_at
    ; status
    }
  in
  let* () = validate_candidate_for_persistence candidate in
  Ok candidate
;;

(* Decode readable rows and retain every rejection with its line number.
   The caller reports those rejections; the storage owner preserves the
   unreadable rows and refuses compaction while any remain. *)
type parse_report =
  { rows : candidate list
  ; rejected : (int * string) list
  }

let parse_rows content =
  let lines = String.split_on_char '\n' content in
  let rec loop line_number rows rejected = function
    | [] -> { rows = List.rev rows; rejected = List.rev rejected }
    | line :: rest ->
      let line = String.trim line in
      if String.equal line ""
      then loop (line_number + 1) rows rejected rest
      else
        (match Yojson.Safe.from_string line with
         | json ->
           (match candidate_of_json json with
            | Ok candidate -> loop (line_number + 1) (candidate :: rows) rejected rest
            | Error detail ->
              loop (line_number + 1) rows ((line_number, detail) :: rejected) rest)
         | exception Yojson.Json_error detail ->
           loop
             (line_number + 1)
             rows
             ((line_number, "invalid JSON: " ^ detail) :: rejected)
             rest)
  in
  loop 1 [] [] lines
;;

let ordered_latest by_id =
  Candidate_map.bindings by_id
  |> List.map snd
  |> List.sort (fun (left, _) (right, _) -> Int.compare left right)
  |> List.map snd
;;

(* Folds decoded rows into the latest-row-per-id map, continuing the first
   index from [decoded_rows]. Called with the empty map for a whole-store parse
   and with the cached map for the tail read after a cursor, so both index the
   rows the same way. *)
let index_rows ~decoded_rows ~by_id rows =
  List.fold_left
    (fun (index, map) candidate ->
       let first_index =
         match Candidate_map.find_opt candidate.candidate_id map with
         | Some (first_index, _) -> first_index
         | None -> index
       in
       index + 1, Candidate_map.add candidate.candidate_id (first_index, candidate) map)
    (decoded_rows, by_id)
    rows
;;

let latest_candidates rows =
  let _, by_id = index_rows ~decoded_rows:0 ~by_id:Candidate_map.empty rows in
  ordered_latest by_id
;;
