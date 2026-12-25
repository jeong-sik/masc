open Masc_tui_core
open Masc_tui_protocol

type row =
  | Nothing_waiting
  | Waiting of Wire_board_attention.board_attention_waiting
  | Judgment_failed of Wire_board_attention.board_attention_failed
  | Held of Wire_board_attention.board_attention_held
  | Ledger_unread of Wire_board_attention.board_attention_read_error
  | Reading
  | Read_failed of Observed.failure

let rows (slot : Wire_board_attention.board_attention_status Observed.t) =
  match slot with
  | Observed.Value { data = status; _ } ->
      let keeper_rows (keeper : Wire_board_attention.board_attention_keeper) =
        match keeper.waiting, keeper.failed, keeper.held, status.errors with
        | None, None, [], [] -> [ Nothing_waiting ]
        | (Some _ | None), (Some _ | None), ([] | _ :: _), ([] | _ :: _) ->
            List.concat
              [
                List.map (fun waiting -> Waiting waiting) (Option.to_list keeper.waiting);
                List.map (fun failed -> Judgment_failed failed) (Option.to_list keeper.failed);
                List.map (fun held -> Held held) keeper.held;
              ]
      in
      List.concat_map keeper_rows status.keepers
      @ List.map (fun error -> Ledger_unread error) status.errors
  | Observed.Failed failure -> [ Read_failed failure ]
  | Observed.Loading _ | Observed.Absent | Observed.Unreported -> [ Reading ]
