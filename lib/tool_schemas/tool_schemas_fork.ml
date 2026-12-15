type action = Start | Status | Cancel
type definition =
  { action : action
  ; id : string
  ; schema : Masc_domain.tool_schema
  }

let definitions =
  let entry action id name = {action;id;schema=Tool_definition_embedded.schema name} in
  [ entry Start "start" "keeper_fork"
  ; entry Status "status" "keeper_fork_status"
  ; entry Cancel "cancel" "keeper_fork_cancel" ]
;;

let schemas = List.map (fun definition -> definition.schema) definitions
let find_definition name =
  List.find_opt (fun d -> String.equal name d.schema.Masc_domain.name) definitions
;;
