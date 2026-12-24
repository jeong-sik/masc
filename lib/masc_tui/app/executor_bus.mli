(** The bus the executor publishes replies on, and the key under which a newer snapshot replaces an older one. *)

open Masc_tui_core
open Masc_tui_net
open Masc_tui_store

type bus_key =
  | Key_get of Epoch.t * string
  | Key_read of Epoch.t * string * Clock.Mono.t
  | Key_freshness of Epoch.t * Subscriptions.stream_id
  | Key_machine of Epoch.t * Masc_tui_protocol.Wire_machine_stream.subscription
  | Key_memory_diagram of Epoch.t * int
(** Coalesce snapshots for the same workspace and reconnect generation.
    The store rejects stale epochs only after the bus has been drained. *)

val equal_bus_key : bus_key -> bus_key -> bool
val hash_bus_key : bus_key -> int

type bus = (bus_key, Msg.t, Msg.t) Ui_bus.t

val create_bus :
  ?stream_capacity:int -> ?on_wake:(unit -> unit) -> unit -> bus

val get_request_keys : epoch:Masc_tui_core.Epoch.t -> path:string -> requested_at:Masc_tui_core.Clock.Mono.t -> Masc_tui_store.Cmd.get_request -> string option * bus_key
