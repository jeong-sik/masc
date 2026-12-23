(** The three tools of a job a Keeper starts and comes back to: one starts it,
    one reads it, one cancels it. *)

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

module Make (_ : sig
    (** Tool names in [Tool_definition_embedded]. *)

    val start : string
    val status : string
    val cancel : string
  end) : S
