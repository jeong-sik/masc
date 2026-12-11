(** Final Fusion decisions at a selected Keeper's receipt. Only the public
    terminal projection is copied to its private, recipient-bound context. *)
val has_result : Patchbay_signal.trigger_envelope -> bool

val grant :
  config:Workspace.config -> keeper:string -> principal:string ->
  schedule_id:string option -> Patchbay_engine.wake_receipt ->
  (Yojson.Safe.t, string) result

val selected_schedule : Patchbay_engine.wake_receipt -> schedule_id:string -> Yojson.Safe.t

type view = Visible of string list | Recipient_changed | Unavailable
val view :
  config:Workspace.config -> keeper:string -> selected:Yojson.Safe.t list ->
  refs:Patchbay_first_class.payload_ref list -> Yojson.Safe.t -> view
