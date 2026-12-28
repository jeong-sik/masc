(** Server-owned private history projections. A receiver's current store
    generation is indexed once, in bounded steps on the background IO lane.
    Every page still reads the receiver's live operation evidence. *)

type t
type observation = Page of Keeper_direct_request_history.page | Indexing

val create : sw:Eio.Switch.t -> t
(** Starts the worker that builds the indexes. [sw]'s release closes them. *)

val read
  :  t
  -> config:Workspace.config
  -> receiver:string
  -> sender:Keeper_identity.Keeper_id.t
  -> before:Keeper_direct_request_history.cursor option
  -> limit:int
  -> (observation, Keeper_chat_operation_store.error) result
(** The caller has already authorized both Keeper names.
    A successful page proves coverage of a single current ledger snapshot.
    [Indexing] carries no claims about whether any matching record exists. *)
