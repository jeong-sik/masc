(** What the windows that connect an account, or take one out, say. *)

open Masc_tui_core
open Masc_tui_protocol

(** {1 What there is to connect} *)

type part =
  | Here_already
  | Paid of Wire_models.billing

val part : Models_connect.item -> part
val part_title : part -> Say.t
val name : Models_connect.item -> Say.t

val how : Models_connect.item -> Say.t
(** What connecting it takes, or what keeps it from being connected. *)

val may_be_connected : Models_connect.item -> bool

val connected : Models_connect.item -> int
(** How many accounts of it there are. *)

val about : Wire_models.t -> Models_connect.item -> Models_connect.next -> Say.t list
(** Said before it is chosen: that the command of an account it has points
    nowhere, and who calls the account after it. *)

val not_at_its_command : Wire_models.t -> Wire_model_connections.service -> Say.t
(** That its client is on the computer, but not where the command of its
    misdirected accounts points. It names them when there are others. *)

(** {1 Where it is called from} *)

val place_title : Models_connect.placing -> Say.t

val no_order : Say.t
(** The line after the last order. *)

val place_about : Wire_models.t -> Models_connect.placing -> Say.t option
(** [None] while nothing is chosen. *)

val place_narrows :
  Wire_models.t -> Wire_model_connections.t -> Models_connect.placing -> Say.t list
(** That the whole order reads less with it. *)

(** {1 A server of one's own} *)

val field : Models_connect.field -> Say.t

val field_hint : Models_connect.own -> Models_connect.field -> Say.t
(** Stands in the field while it is empty. *)

val about_address : Models_connect.own -> Models_sentence.t option
(** Why the address cannot be connected. *)

(** {1 While it is being connected} *)

val joining_title : string -> Say.t
(** Of the account with this label. *)

(** {1 Taking an account out} *)

val disconnect_title : Wire_models.t -> account:string -> Say.t

val disconnect_about :
  Wire_models.t -> account:string -> Models_panel.cost -> Models_sentence.t list

val left_empty : Wire_models_write.lone_step list -> Models_sentence.t list
(** What becomes of the lists that lose their last step with it. *)

(** {1 Removing a login} *)

val remove_title : Models_connect.kept -> Say.t
val remove_about : Models_connect.kept -> is_sent:bool -> Models_sentence.t list
