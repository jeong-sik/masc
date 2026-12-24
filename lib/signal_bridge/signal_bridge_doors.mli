(** The routes that answer over HTTP and may ask for a token. A web page is
    turned away before anything else is read. Each runs until it fails. *)

module Address = Signal_bridge_address
module Delivery = Signal_bridge_delivery

(** What a client asked for. *)
type head = {
  meth : string;
  target : string;
  fields : (string * string) list;  (** The names in lower case, in order. *)
}

val read_head : Eio.Buf_read.t -> (head, string) result
(** At most 8,192 bytes. Raises as {!Eio.Buf_read.line} does. *)

(** Why a client is turned away. *)
type refusal =
  | Other_method
  | Web_page
  | Unknown_caller

val refusal : Signal_bridge_source.door -> meth:string -> head -> refusal option

val call_poke : Delivery.t -> Signal_bridge_source.door -> Address.t -> unit
(** Answers 202 once masc took the signal and 502 when it did not. *)

val websocket : Delivery.t -> Signal_bridge_source.door -> Address.t -> unit
(** A signal for each message. A connection ends after 256 frames or a minute
    without one. *)
