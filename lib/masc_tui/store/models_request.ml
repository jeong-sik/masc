open Masc_tui_core
open Masc_tui_protocol

type t =
  | Settings of Models_save.request
  | Read_key_settings of { attempt : int; before : string }
  | Connections
  | Ask of { attempt : int; revision : string; steps : Wire_models.spec list }
  | Sign_in of { attempt : int; into : Wire_model_login.into }
  | Hang_up
  | Write_to_login of {
      attempt : int;
      sequence : int;
      login : string;
      input : Wire_setup_login.setup_login_input;
    }
  | Look_up_login of { attempt : int; started : Wire_setup_login.setup_login_receipt }
  | Stop_login of { attempt : int; login : string }
  | Replace_key of { attempt : int; account : string; key : string; revision : string }
  | Remove_login of { attempt : int; service : string; login : string }
  | List_models of Wire_model_listing.request
  | Open_page of External_url.t
  | Copy of string
