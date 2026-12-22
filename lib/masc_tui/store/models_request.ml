open Masc_tui_protocol

type t =
  | Settings of Models_save.request
  | Connections
  | Ask of { attempt : int; steps : Wire_models.spec list }
  | Sign_in of { attempt : int; into : Wire_model_login.into }
  | Hang_up
  | Write_to_login of {
      attempt : int;
      login : string;
      input : Wire_runtime.setup_login_input;
    }
  | Stop_login of { attempt : int; login : string }
  | Replace_key of { account : string; key : string; revision : string }
  | Remove_login of { service : string; login : string }
  | List_models of { account : string }
  | Open_page of string
  | Copy of string
