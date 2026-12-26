(* What a tool call asked a person, for whoever shows the question and whoever
   keeps an answer that comes too late for it. *)

type pending =
  { keeper_name : string
  ; tool_call_id : string
  ; approval_id : string
  ; tool_name : string
  ; args : string
  ; question : string
  ; because : string
  ; asked_at : float
  ; timeout_sec : float option
  }
[@@deriving yojson]

(** What an identical call has in common with this one. [args] are the ones the
    call was made with, not the ones a person is shown. *)
type call =
  { scope : Yojson.Safe.t option
  ; slack_registration : string option
  ; tool_name : string
  ; args : Yojson.Safe.t
  }
[@@deriving yojson]

(** One question about [call]. *)
type ask =
  { call : call
  ; slack_owner_registration : string option
  ; tool_call_id : string
  ; approval_id : string
  }
[@@deriving yojson]

type t =
  { pending : pending
  ; ask : ask
  }
[@@deriving yojson]
