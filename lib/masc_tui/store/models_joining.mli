(** What the server says while an account is connected or asked for an answer,
    put into the window that waits for it. What comes for a window that is
    closed by then changes nothing. *)

open Masc_tui_core
open Masc_tui_protocol

type step = Models_store.t -> Models_store.t * Models_request.t list

val connections : (Wire_model_connections.t, Say.t) result -> step
(** What can be connected was read, or could not be. *)

(** {1 A login} *)

val login_told : attempt:int -> Wire_model_login.told -> step
(** The page to sign in on opens when it is known. Once somebody signed in the
    account is connected, or the one it was for is asked for an answer. *)

val login_ended : attempt:int -> (unit, Say.t) result -> step
(** No more is told of it. When its end was not, the server is asked for it once. *)

val login_known :
  attempt:int -> login:string -> (Wire_model_login.state, Say.t) result -> step
(** What the server said when it was asked, or why it could not be. *)

type admission = Admitted | Declined | Unknown_admission

val login_took : attempt:int -> login:string -> sequence:int -> admission -> step
(** The answer to a submission is distinct from delivery to the program. *)

val login_removed :
  attempt:int -> (Wire_model_kept_login.removed, Say.t) result -> step
(** One no account was on, or what kept the server from removing it. The list is
    read again either way: it may be gone by now, or somebody connected it. *)

(** {1 A key and an answer} *)

val key_replaced : attempt:int -> before:string -> (string, Say.t) result -> step
val key_settings_arrived : Wire_models.t -> step
val key_settings_failed : Models_store.t -> Models_store.t
val check_key_before_retry : attempt:int -> Say.t -> step
(** Discard the submitted secret and read settings again without automatically
    asking a provider that might still hold the old key. *)
val check_told : attempt:int -> Wire_model_check.event -> step
val check_ended : attempt:int -> may_be_asked:bool -> (unit, Say.t) result -> step

(** {1 The models of a server} *)

val listed : request:Wire_model_listing.request -> (Wire_model_listing.answer, Say.t) result -> step
(** For the list of models that asked the server of this account. *)

(** {1 The connection} *)

val lost : reason:Say.t -> Models_store.t -> Models_store.t
(** The connection is another one. What was asked on the old one is answered
    no more, and the windows that wait for it say so. *)
