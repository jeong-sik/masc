(** What moved between a retained review original and the current authority. *)

open Result.Syntax

type pair = { before : Agent_core_sha256.t; after : Agent_core_sha256.t }

type t =
  | Authority of pair
  | Output_contract of pair
  | Both of { authority : pair; output_contract : pair }

let schema = "verifier_review_authority_change/v1"

let answer_format_digest text = Agent_core_sha256.digest_string text

let moved pair = not (Agent_core_sha256.equal pair.before pair.after)

let between ~retained_authority ~current_authority ~retained_format ~current_format =
  let authority = { before = retained_authority; after = current_authority } in
  let output_contract =
    { before = answer_format_digest retained_format; after = answer_format_digest current_format }
  in
  match moved authority, moved output_contract with
  | true, true -> Some (Both { authority; output_contract })
  | true, false -> Some (Authority authority)
  | false, true -> Some (Output_contract output_contract)
  | false, false -> None
;;

let begins_at ~authority ~answer_format t =
  let from_authority pair = Agent_core_sha256.equal pair.before authority in
  let from_format pair = Agent_core_sha256.equal pair.before (answer_format_digest answer_format) in
  match t with
  | Authority pair -> from_authority pair
  | Output_contract pair -> from_format pair
  | Both { authority = moved_authority; output_contract } ->
    from_authority moved_authority && from_format output_contract
;;

let pair_to_json pair =
  `Assoc
    [ "before", `String (Agent_core_sha256.to_hex pair.before)
    ; "after", `String (Agent_core_sha256.to_hex pair.after)
    ]
;;

let to_json t =
  let authority, output_contract =
    match t with
    | Authority authority -> pair_to_json authority, `Null
    | Output_contract output_contract -> `Null, pair_to_json output_contract
    | Both { authority; output_contract } -> pair_to_json authority, pair_to_json output_contract
  in
  `Assoc
    [ "schema", `String schema
    ; "authority", authority
    ; "output_contract", output_contract
    ]
;;

let field ~what key fields =
  match List.assoc_opt key fields with
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "%s has no %s" what key)
;;

(* An absent pair is [None]; a present one must hold two digests that differ,
   because an unmoved pair is not evidence of a change. *)
let pair_of_json ~what = function
  | `Null -> Ok None
  | `Assoc fields ->
    let* () =
      Json_decode_fields.object_members
        ~context:what
        ~required:[ "before"; "after" ]
        fields
    in
    let not_digests = Printf.sprintf "%s values are not digests" what in
    let digest key =
      let* value = field ~what key fields in
      match value with
      | `String text ->
        Result.map_error (fun (_ : Agent_core_sha256.hex_error) -> not_digests) (Agent_core_sha256.of_hex text)
      | _ -> Error not_digests
    in
    let* before = digest "before" in
    let* after = digest "after" in
    if Agent_core_sha256.equal before after
    then Error (Printf.sprintf "%s did not move" what)
    else Ok (Some { before; after })
  | _ -> Error (Printf.sprintf "%s must be an object or null" what)
;;

let of_json = function
  | `Assoc fields ->
    let what = "verifier review authority change" in
    let* () =
      Json_decode_fields.object_members
        ~context:what
        ~required:[ "schema"; "authority"; "output_contract" ]
        fields
    in
    let* () =
      match field ~what "schema" fields with
      | Ok (`String name) when String.equal name schema -> Ok ()
      | Ok _ | Error _ -> Error (what ^ " has an unknown schema")
    in
    let* authority =
      let* json = field ~what "authority" fields in
      pair_of_json ~what:"authority change" json
    in
    let* output_contract =
      let* json = field ~what "output_contract" fields in
      pair_of_json ~what:"answer format change" json
    in
    (match authority, output_contract with
     | Some authority, Some output_contract -> Ok (Both { authority; output_contract })
     | Some authority, None -> Ok (Authority authority)
     | None, Some output_contract -> Ok (Output_contract output_contract)
     | None, None -> Error (what ^ " names nothing that moved"))
  | _ -> Error "verifier review authority change must be an object"
;;

let to_string = function
  | Authority _ -> "the lookup authority changed before dispatch"
  | Output_contract _ -> "the answer format changed before dispatch"
  | Both _ -> "the lookup authority and the answer format changed before dispatch"
;;
