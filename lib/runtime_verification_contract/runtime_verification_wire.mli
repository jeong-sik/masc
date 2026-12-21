(** The verification report shared by the command and account clients.
    Only the command can issue an unmeasured report. Its failure codes
    describe failures before a runtime could be selected. *)

module Contract = Runtime_verification_contract

type 'a problem =
  { code : 'a
  ; message : string
  ; detail : string option
  }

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

val status : measured -> Contract.status

val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result
(** Check the schema, model identity, status and challenge evidence.
    The command and the member endpoint have different detail policies. *)

val member_of_json : Yojson.Safe.t -> (measured, string) result
(** Accept only measurements with the public message and no private detail. *)
