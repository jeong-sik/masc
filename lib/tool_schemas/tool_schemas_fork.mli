(** Immutable schemas for the three owner-scoped fork operations. *)
type action = Start | Status | Cancel
type definition =
  { action : action
  ; id : string
  ; schema : Masc_domain.tool_schema
  }

val definitions : definition list
val schemas : Masc_domain.tool_schema list
val find_definition : string -> definition option
