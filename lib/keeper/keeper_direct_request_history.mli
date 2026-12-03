(** Private direct request history. The caller establishes read authority for
    both Keeper identities before reading the receiver's operation store. *)

type cursor = Keeper_chat_operation_store.request_history_cursor =
  { created_at : float
  ; operation_id : Keeper_chat_operation.Operation_id.t
  }

type entry = Keeper_chat_operation_store.request_history_entry =
  { cursor : cursor
  ; state : Keeper_chat_operation.State_name.t
  ; completed_at : float option
  }

type page = Keeper_chat_operation_store.request_history_page =
  { entries : entry list
  ; next_cursor : cursor option
  }

val read
  : config:Workspace.config
  -> receiver:string
  -> sender:Keeper_identity.Keeper_id.t
  -> before:cursor option
  -> limit:int
  -> (page, Keeper_chat_operation_store.error) result
(** [receiver] is the authenticated route's registered receiver name.
    [before] is exclusive; [None] starts at the newest admission.
    Absence of the receiver's ledger is an empty page. The reader never
    installs an Owner, opens a writer, or returns source or input contents. *)
