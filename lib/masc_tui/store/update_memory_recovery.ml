open Masc_tui_core
open Masc_tui_protocol

let answered ~now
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
