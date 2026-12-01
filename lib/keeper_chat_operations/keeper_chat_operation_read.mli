(** A missing operation is an observation of one successful Keeper-owner lookup. *)
type absence = { keeper_name : string; operation_id : Keeper_operation_id.t }

val unknown_operation_code : string
val public_error_json :
  ?absence:absence -> code:string -> message:string -> incident_id:string -> unit -> Yojson.Safe.t
val confirms_absence : absence -> Yojson.Safe.t -> bool

(** Why the journal rejected a continuation cursor. *)
type cursor_refusal = Offset_past_rows | Offset_inside_row | Cursor_pair_mismatch
val all_of_cursor_refusal : cursor_refusal list
val cursor_refusal_to_wire : cursor_refusal -> string
val cursor_refusal_of_body : string -> cursor_refusal option
(** Strictly read a known cursor refusal from the Keeper operation error
    envelope. Other operation errors and unrelated 400 responses return [None]. *)
