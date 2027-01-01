(** What the Models screen asks of the app. *)

open Masc_tui_core
open Masc_tui_protocol

type t =
  | Settings of Models_save.request
  | Read_key_settings of { attempt : int; before : string }
  | Connections  (** What can be connected, read anew. *)
  | Ask of { attempt : int; revision : string; steps : Wire_models.spec list }
      (** Has each step answer a short question. *)
  | Sign_in of { attempt : int; into : Wire_model_login.into }
      (** Opens the login of a client. *)
  | Hang_up
      (** On the last {!Ask} or {!Sign_in}. The server ends it then. Another one
          hangs up on it too. *)
  | Write_to_login of {
      attempt : int;
      sequence : int;
      login : string;
      input : Wire_setup_login.setup_login_input;
    }
  | Look_up_login of { attempt : int; started : Wire_setup_login.setup_login_receipt }
      (** Its end was not told. *)
  | Stop_login of { attempt : int; login : string }
      (** At once: after {!Hang_up} alone the server takes a while to notice. *)
  | Replace_key of { attempt : int; account : string; key : string; revision : string }
  | Remove_login of { attempt : int; service : string; login : string }
      (** One no account is on. *)
  | List_models of Wire_model_listing.request  (** What its own server has. *)
  | Open_page of External_url.t
  | Copy of string
