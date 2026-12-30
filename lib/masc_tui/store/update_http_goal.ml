open Masc_tui_core
open Masc_tui_protocol

(* The read is sent when the dialog of a Goal opens. By the time it answers, the
   dialog may be closed or be another Goal's: then the answer has no reader. *)
let goal_confirmation ~now ~goal_id
    (result : (Wire_goal_confirmation.standing, Msg.http_error) result) (m : Model.t) =
  match m.inline_modal with
  | Some modal
    when Nav.equal_inline_action_kind modal.kind (Nav.Goal_confirm { goal_id }) -> (
      match result with
      | Ok standing ->
          ( { m with inline_modal = Some { modal with goal_standing = Some standing; error = None } }
          , [] )
      | Error err ->
          Update_reply_failure.err_reply ~now
            ~fail:(fun m ->
              let detail = Msg.http_error_detail err in
              let notice =
                Say.make
                  ~ko:("완료 증명을 읽지 못했습니다: " ^ detail)
                  ~en:("Could not read the proof: " ^ detail)
              in
              { m with inline_modal = Some { modal with error = Some (Say.resolve m.lang notice) } })
            ~source:Health.Source_client_http ~ko:"목표 완료 증명 조회"
            ~en:"Goal confirmation proof fetch" err m)
  | Some _ | None -> (
      match result with
      | Ok _ -> (m, [])
      | Error err ->
          Update_reply_failure.stale_err_reply ~now
            ~source:Health.Source_client_http ~ko:"목표 완료 증명 조회"
            ~en:"Goal confirmation proof fetch" err m)
