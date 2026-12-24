type decision =
  | Relevant
  | Not_relevant
[@@deriving enumerate]

type t =
  { decision : decision
  ; rationale : string
  }

let decision_to_string = function
  | Relevant -> "relevant"
  | Not_relevant -> "not_relevant"
;;

let decision_tokens = List.map decision_to_string all_of_decision

(* Read back through the same labels the tokens are written with, so a label
   exists in one place. *)
let decision_of_string raw =
  List.find_opt
    (fun decision -> String.equal (decision_to_string decision) raw)
    all_of_decision
;;

let to_yojson verdict =
  `Assoc
    [ "decision", `String (decision_to_string verdict.decision)
    ; "rationale", `String verdict.rationale
    ]
;;

let of_yojson json =
  let open Result.Syntax in
  let* fields =
    Json_decode_fields.object_fields
      ~context:"board-attention verdict"
      ~required:[ "decision"; "rationale" ]
      json
  in
  match List.assoc "decision" fields, List.assoc "rationale" fields with
  | `String decision, `String rationale ->
    (match decision_of_string decision with
     | None -> Error (Printf.sprintf "unknown board-attention decision %S" decision)
     | Some decision ->
       let rationale = String.trim rationale in
       if String.equal rationale ""
       then Error "board-attention rationale must not be empty"
       else Ok { decision; rationale })
  | _ -> Error "board-attention verdict fields must be strings"
;;

type batch_item =
  { candidate_id : string
  ; verdict : t
  }

let batch_item_of_yojson ~index json =
  let open Result.Syntax in
  let* fields =
    Json_decode_fields.object_fields
      ~context:(Printf.sprintf "board-attention batch item %d" index)
      ~required:[ "candidate_id"; "decision"; "rationale" ]
      json
  in
  match
    List.assoc "candidate_id" fields, List.assoc "decision" fields, List.assoc "rationale" fields
  with
  | `String candidate_id, `String decision, `String rationale ->
    (match decision_of_string decision with
     | None -> Error (Printf.sprintf "unknown board-attention decision %S" decision)
     | Some decision ->
       let candidate_id = String.trim candidate_id in
       let rationale = String.trim rationale in
       if String.equal candidate_id ""
       then Error "board-attention batch item candidate_id must not be empty"
       else if String.equal rationale ""
       then Error "board-attention rationale must not be empty"
       else Ok { candidate_id; verdict = { decision; rationale } })
  | _ -> Error "board-attention batch item fields must be strings"
;;

let batch_of_yojson json =
  let open Result.Syntax in
  let* fields =
    Json_decode_fields.object_fields
      ~context:"board-attention batch verdict"
      ~required:[ "verdicts" ]
      json
  in
  match List.assoc "verdicts" fields with
  | `List items ->
    let rec decode acc index = function
      | [] -> Ok (List.rev acc)
      | item :: rest ->
        (match batch_item_of_yojson ~index item with
         | Ok decoded -> decode (decoded :: acc) (index + 1) rest
         | Error _ as error -> error)
    in
    decode [] 0 items
  | _ -> Error "board-attention batch verdict field verdicts must be a list"
;;
