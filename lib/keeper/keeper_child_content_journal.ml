module Child = Keeper_child_content
module Journal = Keeper_receiver_journal
open Result.Syntax

type receiver =
  { receiver_generation : string
  ; session_id : string
  ; client_uuid : string
  }

module Subject = struct
  type observation = Child.view
  type nonrec receiver = receiver

  let label = "child content"
  let directory = "child-content-journals/v1"
  let schema = "masc.child_content_journal.v1"
  let application_id = 1296255043
  let version = 1
  let key_column = "observation_key"

  let key (observation : observation) =
    Yojson.Safe.to_string
      (`List
          [ `String observation.observation_id
          ; `Int observation.ordinal
          ; `String
              (match observation.channel with
               | Runtime_claude_stream_event.Text_content -> "text"
               | Runtime_claude_stream_event.Thinking_content -> "thinking")
          ])
  ;;

  let receiver_columns =
    [ ("receiver_generation", fun (receiver : receiver) -> receiver.receiver_generation)
    ; ("session_id", fun (receiver : receiver) -> receiver.session_id)
    ; ("client_uuid", fun (receiver : receiver) -> receiver.client_uuid)
    ]
  ;;

  let layout =
    Journal.Directory
      (fun receiver_generation ->
        Journal.Directory
          (fun session_id ->
            Journal.Store
              (fun client_uuid -> { receiver_generation; session_id; client_uuid })))
  ;;

  let origin (observation : observation) =
    let { Child.keeper_name; invocation; _ } = observation.origin in
    ( keeper_name
    , { receiver_generation = invocation.receiver_generation
      ; session_id = invocation.session_id
      ; client_uuid = invocation.client_uuid
      } )
  ;;

  let to_json = Child.to_json
  let of_json json = Child.of_json json |> Result.map_error Child.error_to_string
  let announce = Keeper_runtime_journal_broadcast.child_content_appended
end

include Journal.Make (Subject)

type t =
  { keeper : (Journal.keeper, Journal.error) result
  ; source : Keeper_native_task_journal.source
  ; redact_text : string -> string
  ; audits : audits
  }

let create ~base_path ~keeper_name ~source ~redact_text =
  { keeper = Journal.keeper ~base_path ~keeper_name
  ; source
  ; redact_text
  ; audits = audits ()
  }
;;

let prepare t ~attempt decision =
  let* (keeper : Journal.keeper) = t.keeper in
  let* child =
    Child.prepare
      ~keeper_name:keeper.keeper_name
      ~source:t.source
      ~attempt
      ~redact_text:t.redact_text
      decision
    |> Result.map_error (fun error ->
      Journal.Invalid_observation (Child.error_to_string error))
  in
  Ok (publication t.audits keeper (Child.view child))
;;

let observe t ~attempt decision = publish (prepare t ~attempt decision)
