let evidence_strings items =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | `String value :: rest -> loop (value :: acc) rest
    | _ :: _ -> Error "evidence entries must be strings"
  in
  loop [] items
;;

let failure ~class_ ~effect_disposition ~code ~message fields =
  Keeper_tool_execution.failure_data
    ~class_
    ~effect_disposition
    ~message
    (`Assoc
       ([ "ok", `Bool false; "error", `String code; "message", `String message ] @ fields))
;;

let audit_fields audit =
  [ "audit_status", `String (Workspace_skill_publish.audit_observation_to_string audit) ]
;;
