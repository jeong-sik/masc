(** A private view of validated purchase events. HTTP reads compare the file identity and length with the
    published cursor, then page the in-memory buyer index. The server-owned worker follows the ledger in bounded chunks
    and publishes a new index only after reaching the committed tip. *)
type t =
  { seq : int  (** The 1-based position in the complete append-only ledger. *)
  ; at : Candle_time.t
  ; item : Keeper_portrait_item.t
  ; amount_milli : int
  }

type page = { receipts : t list; next_before_seq : int option }

type read_error =
  | Preparing
  | Unavailable of string

val read :
  base_path:string ->
  buyer:Keeper_id.Keeper_name.t ->
  before_seq:int option ->
  (page, read_error) result
(** Newest first. [before_seq] is exclusive. Recorded amounts include zero.
    Closing the shop or giving an item away does not remove a receipt. *)

val start : sw:Eio.Switch.t -> base_path:string -> on_change:(unit -> unit) -> unit
(** Start the workspace reader. [on_change] announces newly available pages
    and transitions in availability. It must not block. *)

val wake : unit -> unit
(** Request a worker pass, including after a local append or on a maintenance
    pulse. It never reads the ledger synchronously. *)

module For_testing : sig
  val with_refreshed : base_path:string -> (unit -> 'a) -> 'a
  (** Advance the installed worker to its tip with the same indexing logic as
      a normal pass. Used by router tests with an isolated ledger. *)
end
