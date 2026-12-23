(** Export the finite readiness decision to the browser. Each row is
    evaluated by the same extracted predicate used by runtime-verify.
    [efforts] is every effort a check can ask for. *)
module C = Runtime_verification_contract
module A = Runtime_verification_account

let observations verdict =
  let both f = f false @ f true in
  both (fun response ->
    both (fun identified ->
      both (fun tool_called ->
        both (fun tool_roundtrip ->
          let observed_model = if identified then Some "observed" else None in
          if C.agrees verdict ~response ~observed_model ~tool_called ~tool_roundtrip
          then
            [ `Assoc [ "response", `Bool response; "identified", `Bool identified
                     ; "tool_called", `Bool tool_called; "tool_roundtrip", `Bool tool_roundtrip ] ]
          else []))))
;;

let rule verdict =
  `Assoc [ "status", `String (C.status_name (C.status verdict))
         ; "evidence", `List (observations verdict) ]
;;

let () =
  let records = List.map (fun record ->
    A.recorded_name record, `Bool (match record with A.Made -> true | Existing -> false))
    A.all_of_recorded in
  let failures = List.map (fun code -> C.code_name code, rule (Some code)) C.all_of_code in
  let fields =
    [ "schema", `String C.schema
    ; "path", `String A.path
    ; "waitMs", `Int (int_of_float (A.reply_timeout_s *. 1000.))
    ; "efforts", `List (List.map (fun effort -> `String effort)
                          Llm_provider.Reasoning_effort.all_wire_values)
    ; "records", `Assoc records
    ; "success", rule None
    ; "failures", `Assoc failures ]
  in
  print_endline (Yojson.Safe.pretty_to_string (`Assoc fields))
;;
