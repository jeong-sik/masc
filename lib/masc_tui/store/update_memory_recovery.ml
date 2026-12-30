open Masc_tui_core
open Masc_tui_protocol

module Pending = Knowledge_state.String_map

let begin_request ~keeper ~act (m : Model.t) =
  let submission_id, m = Model.next_modal_submission_id m in
  let pending_memory_acts = Pending.add keeper submission_id m.knowledge.pending_memory_acts in
  ({ m with knowledge = { m.knowledge with pending_memory_acts } },
   Cmd.Post_memory_act { keeper; act; submission_id })

let resume ~now ~keeper (m : Model.t) =
  let m, req = begin_request ~keeper ~act:Wire_world_memory.Act_resume m in
  let m = Model.with_toast ~now ~level:Model.Toast_info
      (Say.make ~ko:("사서 기록기 재개 요청: " ^ keeper)
        ~en:("Requesting librarian writer resume: " ^ keeper)) m in
  (m, [ Cmd.Http_post { epoch = m.epoch; req } ])

let apply_answer ~now
    ~(keeper : string)
    (result : (Wire_world_memory.memory_act_answer, Msg.http_error) result)
    (m : Model.t) =
  match result with
  | Ok ans ->
      let knowledge =
        Knowledge_memory_store.record_memory_act_answer ~keeper ans m.knowledge
      in
      let level, msg =
        match ans with
        | Wire_world_memory.Memory_act_done Writer_open ->
            ( Model.Toast_success
            , Say.make ~ko:(keeper ^ " 기억 기록기가 열렸습니다.")
                ~en:(keeper ^ " memory writer is open.") )
        | Wire_world_memory.Memory_act_done Writer_booting ->
            ( Model.Toast_info
            , Say.make ~ko:(keeper ^ " 기억 기록기가 시작 중입니다.")
                ~en:(keeper ^ " memory writer is starting.") )
        | Wire_world_memory.Memory_act_done
            (Writer_stopped _ | Writer_no_writer | Writer_retired | Writer_refused_at_bottom) ->
            ( Model.Toast_warning
            , Say.make ~ko:(keeper ^ " 복구 작업 후에도 기억 기록기가 작동하지 않습니다.")
                ~en:(keeper ^ " memory writer is unavailable after recovery.") )
        | Wire_world_memory.Memory_act_done (Writer_idle | Writer_asking | Writer_resting) ->
            ( Model.Toast_info
            , Say.make ~ko:(keeper ^ " 기억 기록기 상태가 바뀌었습니다.")
                ~en:(keeper ^ " memory writer state changed.") )
        | Wire_world_memory.Memory_act_refused { code; _ } ->
            ( Model.Toast_warning
            , Say.make
                ~ko:("사서 복구 거절: " ^ code)
                ~en:("Memory recovery refused: " ^ code) )
        | Wire_world_memory.Memory_act_invalid detail ->
            ( Model.Toast_error
            , Say.make
                ~ko:("잘못된 사서 복구 요청: " ^ detail)
                ~en:("Invalid memory act: " ^ detail) )
        | Wire_world_memory.Memory_act_no_writer ->
            ( Model.Toast_info
            , Say.make ~ko:"실행 중인 기억 기록기 없음"
                ~en:"No active memory writer" )
      in
      (Model.with_toast ~now ~level msg { m with knowledge }, [])
  | Error err ->
      let m =
        match m.knowledge.last_memory_act_answer with
        | Some (who, _) when String.equal who keeper ->
            { m with knowledge = { m.knowledge with last_memory_act_answer = None } }
        | None | Some _ -> m
      in
      let next, cmds =
        Update_reply_failure.err_reply ~now
          (* A recovery act is a write: the incident carries the failure. *)
          ~fail:Fun.id
          ~source:(Health.Source_keeper keeper) ~ko:"사서 기억 복구"
          ~en:"Memory recovery act" err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )

let answered ~now ~keeper ~submission_id result (m : Model.t) =
  match Pending.find_opt keeper m.knowledge.pending_memory_acts with
  | Some latest when Int.equal latest submission_id ->
      let pending_memory_acts = Pending.remove keeper m.knowledge.pending_memory_acts in
      apply_answer ~now ~keeper result { m with knowledge = { m.knowledge with pending_memory_acts } }
  | Some _ | None -> (m, [])
