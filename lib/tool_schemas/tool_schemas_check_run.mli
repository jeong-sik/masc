(** Immutable schemas for the three group check run operations (RFC
    a-production-template-brings-qualified-desks-and-typed-checks, D3). *)
type action =
  | Start
  | Status
  | Cancel

type definition =
  { action : action
  ; id : string
  ; schema : Masc_domain.tool_schema
  }

val definitions : definition list
val schemas : Masc_domain.tool_schema list
val find_definition : string -> definition option
