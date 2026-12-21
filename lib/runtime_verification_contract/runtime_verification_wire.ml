module Contract = Runtime_verification_contract

type 'a problem =
  { code : 'a
  ; message : string
  ; detail : string option
  }
[@@deriving yojson { meta = true }]

type measured =
  { runtime_id : string
  ; selected_model : string
  ; observed_model : string option
  ; response : bool
  ; tool_called : bool
  ; tool_roundtrip : bool
  ; failure : Contract.code problem option
  }

type t =
  | Measured of measured
  | Unmeasured of { runtime_id : string; failure : string problem }

(* The same record generates both directions. Optional values must still
   be present as JSON null. The generated reader rejects unknown fields. *)
module Json = struct
  type checks =
    { response : bool
    ; tool_called : bool
    ; tool_roundtrip : bool
    }
  [@@deriving yojson { meta = true }]

  type envelope =
    { schema : string
    ; runtime_id : string
    ; model : string option
    ; observed_model : string option
    ; status : string
    ; checks : checks
    ; failure : string problem option
    }
  [@@deriving yojson { meta = true }]
end

let status m = Contract.status (Option.map (fun failure -> failure.code) m.failure)

let to_json report =
  let envelope : Json.envelope =
    match report with
    | Measured m ->
      let failure =
        Option.map (fun { code; message; detail } ->
          { code = Contract.code_name code; message; detail }) m.failure in
      { schema = Contract.schema
      ; runtime_id = m.runtime_id
      ; model = Some m.selected_model
      ; observed_model = m.observed_model
      ; status = Contract.status_name (status m)
      ; checks = { response = m.response; tool_called = m.tool_called; tool_roundtrip = m.tool_roundtrip }
      ; failure
      }
    | Unmeasured { runtime_id; failure } ->
      { schema = Contract.schema
      ; runtime_id
      ; model = None
      ; observed_model = None
      ; status = Contract.status_name Contract.Unavailable
      ; checks = { response = false; tool_called = false; tool_roundtrip = false }
      ; failure = Some failure
      }
  in
  Json.envelope_to_yojson envelope
;;

let ( let* ) = Result.bind

let of_json json =
  let* envelope = Json.envelope_of_yojson json in
  let { Json.schema; runtime_id; model = selected_model; observed_model; status;
        checks = { response; tool_called; tool_roundtrip }; failure } = envelope in
  (* The strict generated reader has already seen every required field
     and rejected every unknown name. Any extra occurrence is a duplicate.
     Use the generated keys to avoid rebuilding and sorting a second tree. *)
  let exact keys value =
    List.compare_lengths keys (Yojson.Safe.Util.to_assoc value) = 0 in
  let* () =
    if not (exact Json.Yojson_meta_envelope.keys json
            && exact Json.Yojson_meta_checks.keys (Yojson.Safe.Util.member "checks" json)
            && (Option.is_none failure
                || exact Yojson_meta_problem.keys (Yojson.Safe.Util.member "failure" json)))
    then Error "verification report repeats a key"
    else if not (String.equal schema Contract.schema) then
      Error (Printf.sprintf "schema %S is not %S" schema Contract.schema)
    else if String.trim runtime_id = "" then Error "runtime_id is empty"
    else Ok ()
  in
  match selected_model, failure with
  | Some selected_model, _ ->
    let* failure =
      match failure with
      | None -> Ok None
      | Some { code; message; detail } ->
        (match Contract.find_code code with
         | Some code -> Ok (Some { code; message; detail })
         | None -> Error (Printf.sprintf "unknown failure code %S" code))
    in
    let tag = Option.map (fun failure -> failure.code) failure in
    let derived = Contract.status_name (Contract.status tag) in
    if not (String.equal status derived)
    then Error (Printf.sprintf "status %S disagrees with the failure (%s)" status derived)
    else if String.trim selected_model = "" then Error "the selected model is empty"
    else if Contract.agrees tag ~response ~observed_model ~tool_called ~tool_roundtrip
    then Ok (Measured { runtime_id; selected_model; observed_model; response; tool_called;
                       tool_roundtrip; failure })
    else Error "the model observation and checks disagree with the verdict"
  | None, None -> Error "a report without a model must carry a failure"
  | None, Some { code; message; detail } ->
    if not (String.equal status (Contract.status_name Contract.Unavailable))
    then Error (Printf.sprintf "status %S on a report without a model" status)
    else if Option.is_some observed_model || response || tool_called || tool_roundtrip
    then Error "a report without a model claims an observation or a check"
    else Ok (Unmeasured { runtime_id; failure = { code; message; detail } })
;;

let member_of_json json =
  let* report = of_json json in
  match report with
  | Unmeasured _ -> Error "account verification requires a measurement"
  | Measured { failure = Some { detail = Some _; _ }; _ } ->
    Error "account verification contains private failure detail"
  | Measured { failure = Some { message; _ }; _ } when String.trim message = "" ->
    Error "account verification has an empty failure message"
  | Measured measurement -> Ok measurement
;;
