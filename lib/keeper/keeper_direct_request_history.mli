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

val storage_path
  : config:Workspace.config
  -> receiver:string
  -> (string, Keeper_chat_operation_store.error) result
(** Resolve the receiver's existing ledger path after authorization. *)

val read_covered
  : Keeper_chat_operation_store.request_index
  -> sender:Keeper_identity.Keeper_id.t
  -> before:cursor option
  -> limit:int
  -> (Keeper_chat_operation_store.covered_request_history, Keeper_chat_operation_store.error) result
(** [before] is exclusive; [None] starts at the newest admission. Each
    candidate is checked against its recorded, typed continuation source. *)
