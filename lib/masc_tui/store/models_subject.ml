open Masc_tui_core
open Masc_tui_protocol
open Wire_models_write

let of_row settings (row : Models_rows.t) =
  match row with
  | Without_order | Unused_orders | Off_services | Quiet_jobs -> None
  | Order name | Described { model = name; _ } -> Some (Say.literal name)
  | Context_cap -> Some (Say.make ~ko:"기본 컨텍스트 상한" ~en:"Default context limit")
  | Service name -> Some (Say.literal (Models_words.service settings name))
  | Account { account; _ } -> Some (Models_words.account_of settings account)
  | Empty_seat seat -> Some (Models_words.seat seat).name
  | Job name | Follows_default name -> Some (Models_words.job name).name
  | Step { owner; step; _ } -> (
      let numbered (list : Say.t) =
        Say.make
          ~ko:(Printf.sprintf "%s %d번" list.ko (step + 1))
          ~en:(Printf.sprintf "%s, number %d" list.en (step + 1))
      in
      match owner with
      | In_order name -> Some (numbered (Say.literal name))
      | In_job name -> Some (numbered (Models_words.job name).name)
      | In_seat seat -> Some (Models_words.seat seat).name)
