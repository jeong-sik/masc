type action =
  | Start
  | Status
  | Cancel

type definition =
  { action : action
  ; id : string
  ; schema : Masc_domain.tool_schema
  }

module type S = sig
  type nonrec action = action =
    | Start
    | Status
    | Cancel

  type nonrec definition = definition =
    { action : action
    ; id : string
    ; schema : Masc_domain.tool_schema
    }

  val definitions : definition list
  val schemas : Masc_domain.tool_schema list
  val find_definition : string -> definition option
end

module Make (Tool : sig
    val start : string
    val status : string
    val cancel : string
  end) =
struct
  type nonrec action = action =
    | Start
    | Status
    | Cancel

  type nonrec definition = definition =
    { action : action
    ; id : string
    ; schema : Masc_domain.tool_schema
    }

  let definitions =
    let entry action id name = { action; id; schema = Tool_definition_embedded.schema name } in
    [ entry Start "start" Tool.start
    ; entry Status "status" Tool.status
    ; entry Cancel "cancel" Tool.cancel
    ]
  ;;

  let schemas = List.map (fun definition -> definition.schema) definitions

  let find_definition name =
    List.find_opt (fun d -> String.equal name d.schema.Masc_domain.name) definitions
  ;;
end
